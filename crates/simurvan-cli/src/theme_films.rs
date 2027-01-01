//! `simurvan theme check` proves a theme's films gapless (ADR 0357,
//! alpha 3 plan 5.2), with ffprobe and ffmpeg when they are installed:
//!
//! - every film: a video stream, **no audio stream**, timestamps that start
//!   at 0 (the container's and the stream's, within [`START_SLACK`]);
//! - the intro's last frame is the loop's first, and the loop's last frame
//!   is its first: equal within [`TOLERANCE`], or, where the film moves, no
//!   larger a change than twice the film's own last step, so motion that
//!   carries on through the handoff passes and a jump or a black frame
//!   does not;
//! - the poster: the theme's picture for that film (its still, shown on
//!   battery, with reduced motion and on the lock screen) is the loop's
//!   first frame, within [`POSTER_TOLERANCE`] (a JPEG's loss).
//!
//! Frames are compared as the mean difference per channel (0–255) of the
//! two frames scaled to [`W`]×[`H`] by the same filter. Without ffprobe or
//! ffmpeg the check says `skipped: ffmpeg not installed`, never ok.

use simurvan_theme::Theme;
use simurvan_theme::background::{self, Films};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

/// The size frames are compared at.
const W: u32 = 64;
const H: u32 = 36;
/// Two frames are the same frame within this mean difference per channel.
pub(crate) const TOLERANCE: f64 = 3.0;
/// A picture is the loop's first frame within this (a JPEG's loss).
pub(crate) const POSTER_TOLERANCE: f64 = 6.0;
/// Timestamps start at 0 within this many seconds.
const START_SLACK: f64 = 0.001;
/// The longest one ffmpeg or ffprobe run may take.
const RUN_LIMIT: Duration = Duration::from_secs(60);

/// The two programs, found on `PATH` (or named by `SIMURVAN_FFMPEG` and
/// `SIMURVAN_FFPROBE`, for tests that need them absent).
#[derive(Debug, Clone)]
pub(crate) struct Ff {
    pub ffmpeg: PathBuf,
    pub ffprobe: PathBuf,
}

fn on_path(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path)
        .map(|d| d.join(name))
        .find(|p| std::fs::metadata(p).is_ok_and(|m| m.is_file()))
}

impl Ff {
    pub(crate) fn find() -> Option<Self> {
        let pick = |var: &str, name: &str| match std::env::var_os(var) {
            Some(v) if !v.is_empty() => {
                let p = PathBuf::from(v);
                std::fs::metadata(&p)
                    .is_ok_and(|m| m.is_file())
                    .then_some(p)
            }
            _ => on_path(name),
        };
        Some(Self {
            ffmpeg: pick("SIMURVAN_FFMPEG", "ffmpeg")?,
            ffprobe: pick("SIMURVAN_FFPROBE", "ffprobe")?,
        })
    }
}

/// The outcome of checking one theme's films.
#[derive(Debug, Clone, PartialEq)]
pub(crate) enum Outcome {
    /// The theme has no film.
    None,
    /// ffmpeg or ffprobe is not installed.
    Skipped,
    /// Each film and handoff checked; the problems found (empty: gapless).
    Checked { films: usize, problems: Vec<String> },
}

/// One film and its handoffs to check: the intro, the loop, the picture
/// that is its poster; `label` names it in what is said.
#[derive(Debug, Clone)]
struct Set {
    label: String,
    intro: Option<PathBuf>,
    looped: Option<PathBuf>,
    posters: Vec<PathBuf>,
}

/// The films of `t`, as the wallpaper layer would find them (ADR 0355):
/// the theme's own and one set per picture stem, each with the still it
/// belongs to as its poster (ADR 0399). A film for one picture
/// (`backgrounds/loops/<stem>.*`) belongs to the pictures of that stem.
/// The theme's own film (`loop.*`, or `[background]`'s) belongs to the
/// theme's picture alone: `[background]`'s `path`, else its first
/// wallpaper. Its other wallpapers are pictures of their own, never
/// compared with that film (Saman, 2026-12-31: wallpapers 2 to 4 were
/// said not to be `loop.mp4`'s first frame). Which film a picture plays is
/// still [`background::Plan::films_for`], the shell's choice, so a
/// picture with a film of its own is never the theme film's poster.
fn sets(t: &Theme) -> Vec<Set> {
    let plan = background::plan(t);
    let path = |s: &Option<String>| s.as_ref().map(PathBuf::from);
    let plays = |p: &str, films: &Films| {
        plan.films_for(Some(p))
            .is_some_and(|f| std::ptr::eq(f, films))
    };
    let mut out = Vec::new();
    if !plan.films.is_empty() {
        let posters = t
            .picture_path()
            .filter(|p| plays(p, &plan.films))
            .map(PathBuf::from)
            .into_iter()
            .collect();
        out.push(Set {
            label: "the theme's film".to_owned(),
            intro: path(&plan.films.intro),
            looped: path(&plan.films.looped),
            posters,
        });
    }
    for (stem, f) in &plan.films_by_stem {
        if f.is_empty() {
            continue;
        }
        let posters = t
            .pictures
            .iter()
            .filter(|p| plays(p, f))
            .map(PathBuf::from)
            .collect();
        out.push(Set {
            label: format!("{stem}'s film"),
            intro: path(&f.intro),
            looped: path(&f.looped),
            posters,
        });
    }
    out
}

/// Run `cmd` to its end within [`RUN_LIMIT`]; its standard output.
fn run(cmd: Command) -> Result<Vec<u8>, String> {
    use std::io::Read as _;
    run_with(cmd, |mut out| {
        let mut b = Vec::new();
        out.read_to_end(&mut b).map(|_| b)
    })
}

/// The last `keep` whole frames of `size` bytes `r` gives, read as a
/// stream: never more than `keep` frames held (review on #416).
pub(crate) fn last_frames(
    mut r: impl std::io::Read,
    size: usize,
    keep: usize,
) -> std::io::Result<Vec<Vec<u8>>> {
    let mut held: std::collections::VecDeque<Vec<u8>> = std::collections::VecDeque::new();
    loop {
        let mut frame = vec![0_u8; size];
        let mut got = 0;
        while got < size {
            match r.read(&mut frame[got..])? {
                0 => return Ok(held.into_iter().collect()),
                n => got += n,
            }
        }
        if held.len() == keep {
            held.pop_front();
        }
        held.push_back(frame);
    }
}

/// Run `cmd` to its end within [`RUN_LIMIT`], its standard output read by
/// `read` on a thread of its own; what `read` made.
fn run_with<T: Send + 'static>(
    mut cmd: Command,
    read: impl FnOnce(std::process::ChildStdout) -> std::io::Result<T> + Send + 'static,
) -> Result<T, String> {
    use std::io::Read as _;
    let mut child = cmd
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| e.to_string())?;
    let out = child.stdout.take().ok_or("no output")?;
    let mut err = child.stderr.take().ok_or("no output")?;
    let reader = std::thread::spawn(move || read(out));
    let err_reader = std::thread::spawn(move || {
        let mut s = String::new();
        let _ = err.read_to_string(&mut s);
        s
    });
    let start = std::time::Instant::now();
    let status = loop {
        if let Some(s) = child.try_wait().map_err(|e| e.to_string())? {
            break s;
        }
        if start.elapsed() > RUN_LIMIT {
            let _ = child.kill();
            let _ = child.wait();
            return Err(format!("took longer than {} s", RUN_LIMIT.as_secs()));
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    let bytes = reader
        .join()
        .map_err(|_| "its output was lost".to_owned())?
        .map_err(|e| e.to_string())?;
    let said = err_reader.join().unwrap_or_default();
    if status.success() {
        Ok(bytes)
    } else {
        Err(said.lines().next().unwrap_or("failed").to_owned())
    }
}

/// What ffprobe says of a film.
#[derive(Debug, Clone, PartialEq)]
struct Probe {
    video: bool,
    audio: bool,
    starts: Vec<f64>,
    /// The container's length in seconds, when it says.
    duration: Option<f64>,
}

fn probe(ff: &Ff, film: &Path) -> Result<Probe, String> {
    let mut c = Command::new(&ff.ffprobe);
    c.args([
        "-v",
        "error",
        "-show_entries",
        "stream=codec_type,start_time:format=start_time,duration",
        "-of",
        "json",
    ])
    .arg(film);
    let out = run(c)?;
    let v: serde_json::Value = serde_json::from_slice(&out).map_err(|e| format!("ffprobe: {e}"))?;
    let streams = v["streams"].as_array().cloned().unwrap_or_default();
    let kind = |k: &str| streams.iter().any(|s| s["codec_type"] == k);
    let num = |x: &serde_json::Value| x.as_str().and_then(|s| s.parse::<f64>().ok());
    let mut starts: Vec<f64> = streams
        .iter()
        .filter(|s| s["codec_type"] == "video")
        .filter_map(|s| num(&s["start_time"]))
        .collect();
    starts.extend(num(&v["format"]["start_time"]));
    Ok(Probe {
        video: kind("video"),
        audio: kind("audio"),
        starts,
        duration: num(&v["format"]["duration"]),
    })
}

/// From how far into a film of `duration` seconds its last frames are
/// read: its last three seconds; a short or unknown one from its start
/// (`-sseof` past a film's start reads nothing at times, so it is never
/// used).
fn tail_from(duration: Option<f64>) -> Option<f64> {
    duration.filter(|d| *d > 4.0).map(|d| d - 3.0)
}

/// Which frames [`frames`] reads.
#[derive(Debug, Clone, Copy)]
enum Which {
    /// The first frame (a picture's only one).
    First,
    /// The last three, of a film this many seconds long when known.
    Last(Option<f64>),
}

/// Frames of `file` as RGB at [`W`]×[`H`], as `which` says (the last
/// three read as [`tail_from`] says; fewer when there are fewer).
fn frames(ff: &Ff, file: &Path, which: Which) -> Result<Vec<Vec<u8>>, String> {
    let mut c = Command::new(&ff.ffmpeg);
    c.args(["-v", "error", "-nostdin"]);
    if let Which::Last(length) = which
        && let Some(from) = tail_from(length)
    {
        c.args(["-ss", &format!("{from:.3}")]);
    }
    c.arg("-i").arg(file).args([
        "-an",
        "-vf",
        &format!("scale={W}:{H}:flags=area,format=rgb24"),
    ]);
    if matches!(which, Which::First) {
        c.args(["-frames:v", "1"]);
    }
    c.args(["-f", "rawvideo", "-pix_fmt", "rgb24", "-"]);
    let size = (W * H * 3) as usize;
    let keep = if matches!(which, Which::First) { 1 } else { 3 };
    let got = run_with(c, move |out| last_frames(out, size, keep))?;
    if got.is_empty() {
        return Err("no frame could be read".to_owned());
    }
    Ok(got)
}

/// The mean difference per channel of two frames of one size, 0–255.
pub(crate) fn difference(a: &[u8], b: &[u8]) -> f64 {
    if a.len() != b.len() || a.is_empty() {
        return f64::INFINITY;
    }
    let sum: u64 = a
        .iter()
        .zip(b)
        .map(|(x, y)| u64::from(x.abs_diff(*y)))
        .sum();
    #[allow(clippy::cast_precision_loss)]
    let mean = sum as f64 / a.len() as f64;
    mean
}

/// A handoff from `before` (the last frames of the film before it, oldest
/// first) to `after`'s first frame is seamless: within [`TOLERANCE`], or
/// no larger a change than twice the film's step **before** its last frame
/// (review on #416: a flash on the last frame would otherwise raise its
/// own allowance), and the last frame itself no larger a step than that.
/// With fewer than three frames, the strict tolerance. The jump it makes.
pub(crate) fn seamless(before: &[Vec<u8>], after: &[u8]) -> (bool, f64) {
    let Some(last) = before.last() else {
        return (false, f64::INFINITY);
    };
    let jump = difference(last, after);
    let (allowed, last_step_ok) = match before {
        [.., a, b, c] => {
            let allowed = TOLERANCE.max(2.0 * difference(a, b));
            (allowed, difference(b, c) <= allowed)
        }
        _ => (TOLERANCE, true),
    };
    (last_step_ok && jump <= allowed, jump)
}

fn name(p: &Path) -> String {
    p.file_name().map_or_else(
        || p.display().to_string(),
        |f| f.to_string_lossy().into_owned(),
    )
}

fn check_set(ff: &Ff, s: &Set, problems: &mut Vec<String>) {
    let label = &s.label;
    let mut length = std::collections::HashMap::new();
    for film in s.intro.iter().chain(&s.looped) {
        match probe(ff, film) {
            Err(e) => problems.push(format!("{label}: {}: not read: {e}", name(film))),
            Ok(p) => {
                length.insert(film.clone(), p.duration);
                if !p.video {
                    problems.push(format!("{label}: {}: has no video stream", name(film)));
                }
                if p.audio {
                    problems.push(format!(
                        "{label}: {}: has an audio stream; a theme's film is silent (ffmpeg -an)",
                        name(film)
                    ));
                }
                if let Some(t) = p.starts.iter().find(|t| t.abs() > START_SLACK) {
                    problems.push(format!(
                        "{label}: {}: timestamps start at {t:.3} s, not 0",
                        name(film)
                    ));
                }
            }
        }
    }
    let first = |f: &Path| frames(ff, f, Which::First).map(|mut v| v.remove(0));
    let last = |f: &PathBuf| frames(ff, f, Which::Last(length.get(f).copied().flatten()));
    let Some(looped) = &s.looped else {
        // An intro alone is decoded too, never passed on its metadata
        // alone (review on #416).
        if let Some(intro) = &s.intro
            && let Err(e) = last(intro)
        {
            problems.push(format!("{label}: {}: {e}", name(intro)));
        }
        return;
    };
    let loop_first = match first(looped) {
        Ok(f) => f,
        Err(e) => {
            problems.push(format!("{label}: {}: {e}", name(looped)));
            return;
        }
    };
    match last(looped) {
        Ok(end) => {
            let (ok, d) = seamless(&end, &loop_first);
            if !ok {
                problems.push(format!(
                    "{label}: {}: its last frame is not its first (difference {d:.1}, at most {TOLERANCE}); the loop jumps",
                    name(looped)
                ));
            }
        }
        Err(e) => problems.push(format!("{label}: {}: {e}", name(looped))),
    }
    if let Some(intro) = &s.intro {
        match last(intro) {
            Ok(end) => {
                let (ok, d) = seamless(&end, &loop_first);
                if !ok {
                    problems.push(format!(
                        "{label}: {}'s last frame is not {}'s first (difference {d:.1}, at most {TOLERANCE}); the handoff jumps",
                        name(intro),
                        name(looped)
                    ));
                }
            }
            Err(e) => problems.push(format!("{label}: {}: {e}", name(intro))),
        }
    }
    for poster in s.posters.iter().filter(|p| p.is_file()) {
        match first(poster) {
            Ok(p) => {
                let d = difference(&p, &loop_first);
                if d > POSTER_TOLERANCE {
                    problems.push(format!(
                        "{label}: its poster {} is not {}'s first frame (difference {d:.1}, at most {POSTER_TOLERANCE}); the still and the film differ",
                        name(poster),
                        name(looped)
                    ));
                }
            }
            Err(e) => problems.push(format!("{label}: {}: {e}", name(poster))),
        }
    }
}

/// Check `t`'s films with `ff` (none: [`Outcome::Skipped`] when it has any).
pub(crate) fn check(t: &Theme, ff: Option<&Ff>) -> Outcome {
    let sets = sets(t);
    if sets.is_empty() {
        return Outcome::None;
    }
    let Some(ff) = ff else {
        return Outcome::Skipped;
    };
    let mut problems = Vec::new();
    let mut films = 0;
    for s in &sets {
        films += usize::from(s.intro.is_some()) + usize::from(s.looped.is_some());
        check_set(ff, s, &mut problems);
    }
    Outcome::Checked { films, problems }
}

/// Whether `theme check` may say a theme with this outcome is `ok`: only
/// when its films were proven, or it has none (review on #416).
pub(crate) fn ok_line(outcome: &Outcome) -> bool {
    match outcome {
        Outcome::None => true,
        Outcome::Skipped => false,
        Outcome::Checked { problems, .. } => problems.is_empty(),
    }
}

/// The line `theme check` says for `name`'s films, and whether it failed.
pub(crate) fn said(name: &str, outcome: &Outcome) -> (Option<String>, bool) {
    match outcome {
        Outcome::None => (None, false),
        Outcome::Skipped => (
            Some(format!(
                "{name}: films: skipped: ffmpeg not installed (install ffmpeg to prove them gapless)"
            )),
            false,
        ),
        Outcome::Checked { films, problems } if problems.is_empty() => (
            Some(format!(
                "{name}: films: gapless ({films} checked: silent, from 0, handoffs and poster)"
            )),
            false,
        ),
        Outcome::Checked { problems, .. } => (
            Some(
                problems
                    .iter()
                    .map(|p| format!("{name}: films: {p}"))
                    .collect::<Vec<_>>()
                    .join("\n"),
            ),
            true,
        ),
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
    use super::*;

    #[test]
    fn the_end_of_a_film_is_read_from_its_last_seconds() {
        assert_eq!(tail_from(None), None);
        assert_eq!(tail_from(Some(1.0)), None);
        assert_eq!(tail_from(Some(4.0)), None);
        assert_eq!(tail_from(Some(10.0)), Some(7.0));
    }

    #[test]
    fn frames_compare_by_mean_difference() {
        let a = vec![10_u8; 12];
        let mut b = a.clone();
        assert!(difference(&a, &b).abs() < f64::EPSILON);
        b[0] = 22;
        assert!((difference(&a, &b) - 1.0).abs() < 1e-9);
        assert!(difference(&a, &b[..6]).is_infinite());
    }

    /// The same frame passes; a still film that jumps fails; a moving
    /// one whose handoff is its own step passes; a jump far larger than
    /// its step fails.
    #[test]
    fn a_handoff_is_its_own_step_at_most() {
        let f = |v: u8| vec![v; 30];
        assert!(seamless(&[f(50), f(50)], &f(51)).0);
        assert!(!seamless(&[f(50), f(50)], &f(90)).0);
        assert!(seamless(&[f(30), f(40), f(50)], &f(60)).0);
        assert!(!seamless(&[f(46), f(48), f(50)], &f(90)).0);
        assert!(!seamless(&[], &f(1)).0);
    }

    /// review on #416: a flash on the last frame cannot raise its own
    /// allowance; the step allowed is the one before it.
    #[test]
    fn a_last_frame_flash_is_no_step() {
        let f = |v: u8| vec![v; 30];
        // White, white, black, then white again: a black flash.
        assert!(!seamless(&[f(255), f(255), f(0)], &f(255)).0);
        // Motion carried on, frame by frame, passes.
        assert!(seamless(&[f(30), f(40), f(50)], &f(60)).0);
        // Two frames only: the strict tolerance.
        assert!(!seamless(&[f(40), f(50)], &f(60)).0);
        assert!(seamless(&[f(50), f(50)], &f(51)).0);
    }

    /// review on #416: an intro with no loop is decoded too, never passed
    /// on its metadata alone.
    #[test]
    fn an_intro_alone_is_decoded() {
        let Some(ff) = ff() else { return };
        let (_tmp, dir) = folder();
        film(&ff, &dir.join("intro.mp4"), &colour("0x204060", 1.0), &[]);
        let t = theme_in(&dir);
        let broken = Ff {
            ffmpeg: PathBuf::from("/bin/false"),
            ffprobe: ff.ffprobe.clone(),
        };
        let Outcome::Checked { problems, .. } = check(&t, Some(&broken)) else {
            panic!("not checked");
        };
        assert!(!problems.is_empty(), "an undecoded intro passed");
        match check(&t, Some(&ff)) {
            Outcome::Checked { problems, .. } => assert!(problems.is_empty(), "{problems:?}"),
            other => panic!("{other:?}"),
        }
    }

    /// review on #416: every picture of a stem is that film's poster.
    #[test]
    fn every_poster_of_a_stem_is_checked() {
        let Some(ff) = ff() else { return };
        let (_tmp, dir) = folder();
        std::fs::create_dir_all(dir.join("backgrounds/loops")).unwrap();
        std::fs::create_dir_all(dir.join("wallpapers")).unwrap();
        film(
            &ff,
            &dir.join("backgrounds/loops/forest.mp4"),
            &colour("0x306030", 1.0),
            &[],
        );
        for (n, rgb) in [(1, [0x30, 0x60, 0x30]), (2, [250, 0, 250])] {
            image::RgbImage::from_pixel(64, 36, image::Rgb(rgb))
                .save_with_format(
                    dir.join(format!("wallpapers/{n}-forest.jpg")),
                    image::ImageFormat::Jpeg,
                )
                .unwrap();
        }
        let t = theme_in(&dir);
        let Outcome::Checked { problems, .. } = check(&t, Some(&ff)) else {
            panic!("not checked");
        };
        let all = problems.join("\n");
        assert!(all.contains("2-forest.jpg"), "{all}");
        assert!(!all.contains("1-forest.jpg"), "{all}");
    }

    /// Greptile on #416: a film's posters are the pictures that play it,
    /// chosen as the wallpaper layer chooses (`Plan::films_for`): the
    /// theme's own film is checked against the theme's own picture alone
    /// (ADR 0399, 0414), and never against a picture that has one.
    #[test]
    fn each_film_is_checked_against_the_pictures_that_play_it() {
        let (_tmp, dir) = folder();
        for f in [
            "wallpapers/1-forest.jpg",
            "wallpapers/2-sea.jpg",
            "wallpapers/3-dune.jpg",
            "backgrounds/loops/forest.mp4",
            "intro.mp4",
            "loop.mp4",
        ] {
            let p = dir.join(f);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, b"x").unwrap();
        }
        let t = theme_in(&dir);
        let got = sets(&t);
        let posters = |label: &str| -> Vec<String> {
            got.iter()
                .find(|s| s.label == label)
                .unwrap_or_else(|| panic!("no set {label}"))
                .posters
                .iter()
                .map(|p| name(p))
                .collect()
        };
        // The theme's picture (1-forest) plays its own film, so the
        // theme's film has no still of its own to match (ADR 0399).
        assert_eq!(posters("the theme's film"), Vec::<String>::new());
        assert_eq!(posters("forest's film"), ["1-forest.jpg"]);
    }

    /// Saman, 2026-12-31 (ADR 0399): a theme with four wallpapers and one
    /// `loop.mp4` that belongs to wallpaper 1 was told wallpapers 2 to 4
    /// are not the film's first frame. The film's poster is the theme's
    /// picture alone; failed before the fix (all four were posters).
    #[test]
    fn the_theme_film_is_compared_with_its_own_still_only() {
        let (_tmp, dir) = folder();
        for f in [
            "wallpapers/1-dusk.jpg",
            "wallpapers/2-sea.jpg",
            "wallpapers/3-dune.jpg",
            "wallpapers/4-snow.jpg",
            "loop.mp4",
        ] {
            let p = dir.join(f);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, b"x").unwrap();
        }
        let t = theme_in(&dir);
        let got = sets(&t);
        assert_eq!(got.len(), 1);
        let posters: Vec<String> = got[0].posters.iter().map(|p| name(p)).collect();
        assert_eq!(posters, ["1-dusk.jpg"]);
    }

    /// review on #416: the end of a film is read as a stream and only the
    /// last frames are held; a part frame at the end is no frame.
    #[test]
    fn only_the_last_frames_are_held() {
        let stream: Vec<u8> = (1..=5_u8).flat_map(|f| vec![f; 4]).chain([9, 9]).collect();
        let got = last_frames(std::io::Cursor::new(stream), 4, 2).unwrap();
        assert_eq!(got, vec![vec![4; 4], vec![5; 4]]);
        let one = last_frames(std::io::Cursor::new(vec![7_u8; 4]), 4, 2).unwrap();
        assert_eq!(one, vec![vec![7; 4]]);
        assert_eq!(
            last_frames(std::io::Cursor::new(vec![1_u8; 3]), 4, 2).unwrap(),
            Vec::<Vec<u8>>::new()
        );
    }

    /// review on #416: films not checked never read as a theme that is ok.
    #[test]
    fn unchecked_films_are_not_ok() {
        assert!(!ok_line(&Outcome::Skipped));
        assert!(ok_line(&Outcome::None));
        assert!(ok_line(&Outcome::Checked {
            films: 1,
            problems: vec![]
        }));
        assert!(!ok_line(&Outcome::Checked {
            films: 1,
            problems: vec!["x".into()]
        }));
    }

    #[test]
    fn without_ffmpeg_films_are_skipped_never_ok() {
        let (line, failed) = said("calm", &Outcome::Skipped);
        let line = line.unwrap();
        assert!(line.contains("skipped: ffmpeg not installed"), "{line}");
        assert!(!line.contains("ok") || line.contains("skipped"));
        assert!(!failed);
        assert_eq!(said("calm", &Outcome::None), (None, false));
        let (bad, failed) = said(
            "calm",
            &Outcome::Checked {
                films: 2,
                problems: vec!["x".into()],
            },
        );
        assert!(failed);
        assert_eq!(bad.unwrap(), "calm: films: x");
    }

    // ---- With ffmpeg: tiny films made here (skipped without it) -------

    fn ff() -> Option<Ff> {
        let f = Ff::find();
        if f.is_none() {
            eprintln!("skipped: ffmpeg not installed");
        }
        f
    }

    /// Make a film from a lavfi graph: `extra` adds inputs or options.
    fn film(ff: &Ff, out: &Path, graph: &str, extra: &[&str]) {
        let mut c = Command::new(&ff.ffmpeg);
        c.args(["-v", "error", "-y", "-f", "lavfi", "-i", graph]);
        c.args(extra);
        c.args(["-c:v", "mpeg4", "-q:v", "2", "-pix_fmt", "yuv420p"]);
        c.arg(out);
        let s = c.status().unwrap();
        assert!(s.success(), "ffmpeg made no {}", out.display());
    }

    fn colour(c: &str, secs: f64) -> String {
        format!("color=c={c}:s=64x36:r=10:d={secs}")
    }

    /// A theme folder named for its theme, `films`.
    fn folder() -> (tempfile::TempDir, PathBuf) {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("films");
        std::fs::create_dir(&dir).unwrap();
        (tmp, dir)
    }

    fn theme_in(dir: &Path) -> Theme {
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .unwrap()
            .1
            .replace("name = \"night\"", "name = \"films\"");
        std::fs::write(dir.join("colors.toml"), night).unwrap();
        Theme::from_folder(dir).unwrap()
    }

    #[test]
    fn gapless_films_pass() {
        let Some(ff) = ff() else { return };
        let (_tmp, dir) = folder();
        film(
            &ff,
            &dir.as_path().join("intro.mp4"),
            &colour("0x204060", 1.0),
            &[],
        );
        film(
            &ff,
            &dir.as_path().join("loop.mp4"),
            &colour("0x204060", 1.0),
            &[],
        );
        let t = theme_in(dir.as_path());
        match check(&t, Some(&ff)) {
            Outcome::Checked { films, problems } => {
                assert_eq!(films, 2);
                assert!(problems.is_empty(), "{problems:?}");
            }
            other => panic!("{other:?}"),
        }
        assert_eq!(check(&t, None), Outcome::Skipped);
    }

    #[test]
    fn a_jump_audio_and_a_poster_that_differs_fail() {
        let Some(ff) = ff() else { return };
        let (_tmp, dir) = folder();
        // The intro ends red; the loop starts blue and ends green.
        film(
            &ff,
            &dir.as_path().join("intro.mp4"),
            &colour("red", 1.0),
            &[],
        );
        film(
            &ff,
            &dir.as_path().join("loop.mp4"),
            &format!(
                "{}[a];{}[b];[a][b]concat=n=2",
                colour("blue", 0.5),
                colour("green", 0.5)
            ),
            // Silence exactly as long as the film (CI on #493): with
            // `-shortest` against endless silence, ffmpeg under load at
            // times cut the video to nothing, and the loop then read no
            // frame instead of jumping.
            &[
                "-f",
                "lavfi",
                "-i",
                "anullsrc=r=8000:cl=mono:d=1",
                "-c:a",
                "aac",
            ],
        );
        assert!(
            frames(&ff, &dir.as_path().join("loop.mp4"), Which::First).is_ok(),
            "loop.mp4 was made with frames"
        );
        std::fs::create_dir_all(dir.as_path().join("wallpapers")).unwrap();
        image::RgbImage::from_pixel(64, 36, image::Rgb([250, 250, 0]))
            .save_with_format(
                dir.as_path().join("wallpapers/1-films.jpg"),
                image::ImageFormat::Jpeg,
            )
            .unwrap();
        let t = theme_in(dir.as_path());
        let Outcome::Checked { problems, .. } = check(&t, Some(&ff)) else {
            panic!("not checked");
        };
        let all = problems.join("\n");
        assert!(all.contains("audio stream"), "{all}");
        assert!(all.contains("the loop jumps"), "{all}");
        assert!(all.contains("the handoff jumps"), "{all}");
        assert!(all.contains("poster"), "{all}");
    }

    #[test]
    fn a_film_for_one_picture_is_checked_with_that_picture() {
        let Some(ff) = ff() else { return };
        let (_tmp, dir) = folder();
        std::fs::create_dir_all(dir.as_path().join("backgrounds/loops")).unwrap();
        std::fs::create_dir_all(dir.as_path().join("wallpapers")).unwrap();
        film(
            &ff,
            &dir.as_path().join("backgrounds/loops/forest.mp4"),
            &colour("0x306030", 1.0),
            &[],
        );
        image::RgbImage::from_pixel(64, 36, image::Rgb([0x30, 0x60, 0x30]))
            .save_with_format(
                dir.as_path().join("wallpapers/1-forest.jpg"),
                image::ImageFormat::Jpeg,
            )
            .unwrap();
        let t = theme_in(dir.as_path());
        match check(&t, Some(&ff)) {
            Outcome::Checked { films, problems } => {
                assert_eq!(films, 1);
                assert!(problems.is_empty(), "{problems:?}");
            }
            other => panic!("{other:?}"),
        }
    }
}
