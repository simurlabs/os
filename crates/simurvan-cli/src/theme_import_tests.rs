//! ADR 0420: installing a community theme from a real git repository
//! (made here, fetched over file://), with no network.
#![allow(clippy::unwrap_used, clippy::panic, clippy::expect_used)]

use super::*;
use std::os::unix::fs::PermissionsExt as _;

const PALETTE: &str = "mode = \"dark\"\naccent = \"#7aa2f7\"\nselection = \"#283457\"\nmuted = \"#565f89\"\nbackground = \"#1a1b26\"\nforeground = \"#c0caf5\"\nbright_foreground = \"#e0e6ff\"\nred = \"#f7768e\"\ngreen = \"#9ece6a\"\nyellow = \"#e0af68\"\nblue = \"#7aa2f7\"\nmagenta = \"#bb9af7\"\ncyan = \"#7dcfff\"\nbright_red = \"#ff899d\"\nbright_green = \"#9fe044\"\nbright_yellow = \"#faba4a\"\nbright_blue = \"#8db0ff\"\nbright_magenta = \"#c7a9ff\"\nbright_cyan = \"#a4daff\"\n";

/// A PNG still's header of 64x36 (signature, IHDR, IDAT, IEND; ADR 0421).
fn png_still() -> Vec<u8> {
    let chunk = |kind: &[u8], data: &[u8]| {
        let mut c = u32::try_from(data.len()).unwrap().to_be_bytes().to_vec();
        c.extend_from_slice(kind);
        c.extend_from_slice(data);
        c.extend_from_slice(&[0; 4]);
        c
    };
    let mut b = b"\x89PNG\r\n\x1a\n".to_vec();
    b.extend(chunk(b"IHDR", &[0, 0, 0, 64, 0, 0, 0, 36, 8, 6, 0, 0, 0]));
    b.extend(chunk(b"IDAT", &[0; 4]));
    b.extend(chunk(b"IEND", &[]));
    b
}

/// An animated WebP's header (VP8X with its animation flag; ADR 0421).
fn webp_moving() -> Vec<u8> {
    let mut b = b"RIFF\x16\0\0\0WEBPVP8X\x0a\0\0\0".to_vec();
    b.extend_from_slice(&[0x12, 0, 0, 0, 63, 0, 0, 35, 0, 0]);
    b
}

fn sh(dir: &Path, args: &[&str]) -> String {
    let out = Command::new("git")
        .arg("-C")
        .arg(dir)
        .args([
            "-c",
            "user.name=t",
            "-c",
            "user.email=t@t",
            "-c",
            "commit.gpgsign=false",
        ])
        .args(args)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "{args:?}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8_lossy(&out.stdout).trim().to_owned()
}

/// A theme repository as authors make them, committed; its commit id.
fn repo(dir: &Path) -> String {
    std::fs::create_dir_all(dir.join("backgrounds/intros")).unwrap();
    std::fs::write(dir.join("colors.toml"), PALETTE).unwrap();
    std::fs::write(
        dir.join("LICENSE"),
        "MIT License\nCopyright (c) 2026 Someone\n",
    )
    .unwrap();
    std::fs::write(dir.join("preview.png"), b"\x89PNG\r\n\x1a\npreview").unwrap();
    std::fs::write(
        dir.join("backgrounds/01-Harbor_Dusk.jpg"),
        b"\xff\xd8\xff\xe0jpeg-bytes",
    )
    .unwrap();
    std::fs::write(dir.join("backgrounds/02-poster.png"), png_still()).unwrap();
    std::fs::write(dir.join("backgrounds/05-spin.webp"), webp_moving()).unwrap();
    std::fs::write(
        dir.join("backgrounds/intros/05-spin.mp4"),
        b"\0\0\0\x18ftypmp42spin",
    )
    .unwrap();
    std::fs::write(
        dir.join("backgrounds/intros/01-Harbor_Dusk.mp4"),
        b"\0\0\0\x18ftypmp42film",
    )
    .unwrap();
    std::fs::write(dir.join("neovim.lua"), "os.execute('boom')").unwrap();
    std::fs::write(dir.join("backgrounds/03-run.jpg"), b"\xff\xd8\xffrun").unwrap();
    std::fs::set_permissions(
        dir.join("backgrounds/03-run.jpg"),
        std::fs::Permissions::from_mode(0o755),
    )
    .unwrap();
    std::os::unix::fs::symlink("/etc/passwd", dir.join("backgrounds/04-elsewhere.jpg")).unwrap();
    sh(dir, &["init", "-q"]);
    sh(dir, &["add", "-A"]);
    sh(dir, &["commit", "-q", "-m", "theme"]);
    sh(dir, &["rev-parse", "HEAD"])
}

fn entry(repo_dir: &Path, commit: &str) -> Entry {
    let p = palette::read("colors.toml", PALETTE, false).unwrap();
    Entry {
        slug: "harbor-dusk".into(),
        title: "Harbor Dusk".into(),
        artist: "someone".into(),
        artist_url: Some("https://github.com/someone".into()),
        description: Some("A harbour at dusk".into()),
        mode: Variant::Dark,
        hue: "blue".into(),
        tags: vec![],
        stars: 1,
        added: "2026-12-01".into(),
        repo: format!("file://{}", repo_dir.display()),
        commit: commit.to_owned(),
        license: Some("MIT".into()),
        pictures: 4,
        still_pictures: Some(2),
        bytes: 100,
        has_film: true,
        supertheme: false,
        thumb: None,
        preview: None,
        palette: p.palettes[0].clone(),
    }
}

struct Here {
    _tmp: tempfile::TempDir,
    repo: PathBuf,
    own: PathBuf,
    cache: PathBuf,
    share: PathBuf,
    commit: String,
}

fn here() -> Here {
    let tmp = tempfile::tempdir().unwrap();
    let repo_dir = tmp.path().join("repo");
    let commit = repo(&repo_dir);
    Here {
        repo: repo_dir,
        own: tmp.path().join("themes"),
        cache: tmp.path().join("cache"),
        share: tmp.path().join("share"),
        commit,
        _tmp: tmp,
    }
}

fn roots(h: &Here) -> Roots {
    Roots {
        own: Some(h.own.clone()),
        share: h.share.clone(),
    }
}

fn install(h: &Here, dry_run: bool) -> Result<String, String> {
    install_into(
        &entry(&h.repo, &h.commit),
        &roots(h),
        &h.own,
        &h.cache,
        dry_run,
        false,
    )
}

#[test]
fn a_theme_is_installed_as_a_plain_folder_of_ones_own_with_its_origin() {
    let h = here();
    let said = install(&h, false).unwrap();
    assert!(
        said.contains("installed harbor-dusk by someone (MIT)"),
        "{said}"
    );
    let t = h.own.join("harbor-dusk");
    let mut files: Vec<String> = Vec::new();
    for e in walk(&t) {
        files.push(e.strip_prefix(&t).unwrap().display().to_string());
    }
    files.sort();
    assert_eq!(
        files,
        [
            ".import/colors.toml",
            ".import/origin.toml",
            ".import/report.txt",
            "LICENSE",
            "backgrounds/intros/harbor-dusk.mp4",
            "preview.png",
            "theme.toml",
            "wallpapers/1-harbor-dusk.jpg",
            "wallpapers/2-poster.png",
            "wallpapers/3-run.jpg",
        ]
    );
    // A PNG still comes byte for byte (ADR 0421); the moving WebP and its
    // film are left out, below.
    assert_eq!(
        std::fs::read(t.join("wallpapers/2-poster.png")).unwrap(),
        png_still()
    );
    // Every file 0644, the art byte for byte.
    for f in &files {
        let m = std::fs::symlink_metadata(t.join(f)).unwrap();
        assert!(m.is_file(), "{f}");
        assert_eq!(m.permissions().mode() & 0o777, 0o644, "{f}");
    }
    assert_eq!(
        std::fs::read(t.join("wallpapers/1-harbor-dusk.jpg")).unwrap(),
        std::fs::read(h.repo.join("backgrounds/01-Harbor_Dusk.jpg")).unwrap()
    );
    // A theme like any other: read, with its picture and film.
    let theme = simurvan_theme::Theme::from_folder(&t).unwrap();
    assert_eq!(theme.display_name, "Harbor Dusk");
    let o = import::origin_of(&t).unwrap();
    assert_eq!(
        (o.slug.as_str(), o.commit.as_str()),
        ("harbor-dusk", h.commit.as_str())
    );
    let report = std::fs::read_to_string(t.join(".import/report.txt")).unwrap();
    for left in [
        "neovim.lua",
        "backgrounds/05-spin.webp: a moving WebP picture",
        "backgrounds/intros/05-spin.mp4: the film of a picture left out",
        "backgrounds/04-elsewhere.jpg",
        "its executable bit",
    ] {
        assert!(report.contains(left), "{left} not said:\n{report}");
    }
    // Nothing left behind beside it.
    let hidden: Vec<_> = std::fs::read_dir(&h.own)
        .unwrap()
        .filter_map(Result::ok)
        .filter(|e| e.file_name().to_string_lossy().starts_with('.'))
        .collect();
    assert!(hidden.is_empty(), "{hidden:?}");
}

fn walk(d: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    for e in std::fs::read_dir(d).unwrap().filter_map(Result::ok) {
        let p = e.path();
        if e.file_type().unwrap().is_dir() {
            out.extend(walk(&p));
        } else {
            out.push(p);
        }
    }
    out
}

#[test]
fn simurvans_own_themes_come_first_and_stay_the_default() {
    let h = here();
    install(&h, false).unwrap();
    // A theme of one's own, named after the imported one alphabetically.
    std::fs::create_dir_all(h.own.join("zeta")).unwrap();
    std::fs::write(
        h.own.join("zeta/theme.toml"),
        "name = \"zeta\"\n[seed]\nbase = \"#101010\"\ntext = \"#eeeeee\"\naccent = \"#88aaff\"\n",
    )
    .unwrap();
    let r = roots(&h);
    let names = r.names();
    let pos = |n: &str| names.iter().position(|x| x == n).unwrap();
    for b in simurvan_theme::ROOM_ORDER {
        assert!(pos(b) < pos("zeta"), "{b} after one's own");
    }
    assert!(pos("zeta") < pos("harbor-dusk"), "{names:?}");
    assert_eq!(names.last().map(String::as_str), Some("harbor-dusk"));
    assert!(r.is_imported("harbor-dusk") && !r.is_imported("zeta"));
    // The default theme, first run and reset, is a built-in one.
    let default = simurvan_config::Appearance::default().theme;
    assert!(simurvan_theme::is_builtin(&default) && !r.is_imported(&default));
}

#[test]
fn an_import_never_takes_a_shipped_name_nor_replaces_ones_own() {
    let h = here();
    let mut e = entry(&h.repo, &h.commit);
    e.slug = "sunset".into();
    install_into(&e, &roots(&h), &h.own, &h.cache, false, false).unwrap();
    assert!(h.own.join("sunset-imported/theme.toml").is_file());
    assert!(!h.own.join("sunset").exists());

    // One's own folder of the import's name: refused, untouched.
    let h = here();
    std::fs::create_dir_all(h.own.join("harbor-dusk")).unwrap();
    std::fs::write(h.own.join("harbor-dusk/theme.toml"), "mine").unwrap();
    let e = install(&h, false).unwrap_err();
    assert!(e.contains("never replaced"), "{e}");
    assert_eq!(
        std::fs::read_to_string(h.own.join("harbor-dusk/theme.toml")).unwrap(),
        "mine"
    );
}

#[test]
fn an_imported_theme_changed_by_its_person_is_never_replaced() {
    let h = here();
    install(&h, false).unwrap();
    // Unchanged: installed again (the same commit) by one swap.
    install(&h, false).unwrap();
    let t = h.own.join("harbor-dusk/theme.toml");
    std::fs::write(
        &t,
        format!("{}\n# mine\n", std::fs::read_to_string(&t).unwrap()),
    )
    .unwrap();
    let e = install(&h, false).unwrap_err();
    assert!(e.contains("changed since it was imported"), "{e}");
    assert!(std::fs::read_to_string(&t).unwrap().contains("# mine"));
    // A file added counts as a change too.
    let h = here();
    install(&h, false).unwrap();
    std::fs::write(h.own.join("harbor-dusk/wallpapers/9-mine.jpg"), b"x").unwrap();
    assert!(install(&h, false).is_err());
}

#[test]
fn a_commit_the_repository_does_not_have_installs_nothing() {
    let h = here();
    let e = entry(&h.repo, "0123456789abcdef0123456789abcdef01234567");
    let err = install_into(&e, &roots(&h), &h.own, &h.cache, false, false).unwrap_err();
    assert!(err.contains("could not fetch"), "{err}");
    assert!(!h.own.join("harbor-dusk").exists());
}

#[test]
fn a_dry_run_says_everything_and_writes_nothing() {
    let h = here();
    let said = install(&h, true).unwrap();
    assert!(said.starts_with("would install harbor-dusk"), "{said}");
    assert!(said.contains("neovim.lua"), "{said}");
    assert!(!h.own.exists() || std::fs::read_dir(&h.own).unwrap().next().is_none());
}

#[test]
fn a_file_larger_than_its_tree_says_is_refused() {
    let h = here();
    let git_dir = h.cache.join("g");
    let mut blobs = tree(&git_dir, &format!("file://{}", h.repo.display()), &h.commit).unwrap();
    let b = blobs
        .iter_mut()
        .find(|b| b.entry.path == "colors.toml")
        .unwrap();
    b.entry.size -= 1;
    assert!(blob(&git_dir, b).unwrap_err().contains("not the size"));
}

/// A picture made from a shipped wordmark's hash alone (ADR 0420): grey
/// blocks stepping lighter or darker where the hash says, nothing of the
/// picture it came from. Its band hash is that mark's, so the install
/// must take it for the brand, as it would the real picture.
fn picture_of(mark: &brand::Hash) -> Vec<u8> {
    let (w, h) = (400u32, 200u32);
    let bit = |words: &[u64; 3], i: usize| words[i / 64] >> (63 - i % 64) & 1 == 1;
    let mut img = image::RgbImage::from_pixel(w, h, image::Rgb([128, 128, 128]));
    let (x0, x1, y0, y1) = (100u32, 300u32, 76u32, 124u32);
    for r in 0..8u32 {
        let mut v: i32 = 128;
        for c in 0..25u32 {
            if c > 0 {
                let i = usize::try_from(r * 24 + c - 1).unwrap();
                if bit(&mark.up, i) {
                    v += 5;
                } else if bit(&mark.down, i) {
                    v -= 5;
                }
            }
            let g = u8::try_from(v).unwrap();
            for y in y0 + (y1 - y0) * r / 8..y0 + (y1 - y0) * (r + 1) / 8 {
                for x in x0 + (x1 - x0) * c / 25..x0 + (x1 - x0) * (c + 1) / 25 {
                    img.put_pixel(x, y, image::Rgb([g, g, g]));
                }
            }
        }
    }
    let mut out = std::io::Cursor::new(Vec::new());
    img.write_to(&mut out, image::ImageFormat::Png).unwrap();
    out.into_inner()
}

/// ADR 0420: a picture named for another desktop's brand, and one that is
/// its wordmark under another name, are left out whole and said as brand
/// wallpapers (with the film of the second); a theme left with no picture
/// installs all the same and wears its palette's background.
#[test]
fn brand_wallpapers_are_left_out_and_the_theme_keeps_its_colours() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    let n: String = [0x6f_u8, 0x6d, 0x61, 0x72, 0x63, 0x68, 0x79]
        .iter()
        .map(|b| char::from(*b))
        .collect();
    let mark = brand::Marks::known().hashes[0];
    let quiet = picture_of(&mark);
    let img = image::load_from_memory(&quiet).unwrap().to_rgb8();
    let h = brand::Hash::of_rgb(400, 200, img.as_raw()).unwrap();
    assert!(
        h.distance(&mark) <= brand::MAX_DISTANCE,
        "{}",
        h.distance(&mark)
    );
    std::fs::create_dir_all(dir.join("backgrounds/intros")).unwrap();
    std::fs::write(dir.join("colors.toml"), PALETTE).unwrap();
    std::fs::write(dir.join(format!("backgrounds/1-{n}.png")), png_still()).unwrap();
    std::fs::write(dir.join("backgrounds/2-quiet.png"), &quiet).unwrap();
    std::fs::write(
        dir.join("backgrounds/intros/2-quiet.mp4"),
        b"\0\0\0\x18ftypmp42film",
    )
    .unwrap();
    sh(&dir, &["init", "-q"]);
    sh(&dir, &["add", "-A"]);
    sh(&dir, &["commit", "-q", "-m", "theme"]);
    let commit = sh(&dir, &["rev-parse", "HEAD"]);
    let own = tmp.path().join("themes");
    let roots = Roots {
        own: Some(own.clone()),
        share: tmp.path().join("share"),
    };
    let said = install_into(
        &entry(&dir, &commit),
        &roots,
        &own,
        &tmp.path().join("cache"),
        false,
        false,
    )
    .unwrap();
    assert!(said.contains("installed harbor-dusk"), "{said}");
    let t = own.join("harbor-dusk");
    assert!(!t.join("wallpapers").exists());
    assert!(!t.join("backgrounds").exists());
    let theme = simurvan_theme::Theme::from_folder(&t).unwrap();
    assert_eq!(theme.display_name, "Harbor Dusk");
    let report = std::fs::read_to_string(t.join(".import/report.txt")).unwrap();
    for left in [
        format!("backgrounds/1-{n}.png: brand wallpaper"),
        "backgrounds/2-quiet.png: brand wallpaper".to_owned(),
        "backgrounds/intros/2-quiet.mp4: the film of a picture left out".to_owned(),
    ] {
        assert!(report.contains(&left), "{left} not said:\n{report}");
    }
}

/// Installs the theme committed in `dir` into a fresh `own` folder of
/// `tmp`; the installed folder and its report.
fn install_repo(tmp: &Path, dir: &Path) -> (std::path::PathBuf, String) {
    sh(dir, &["init", "-q"]);
    sh(dir, &["add", "-A"]);
    sh(dir, &["commit", "-q", "-m", "theme"]);
    let commit = sh(dir, &["rev-parse", "HEAD"]);
    let own = tmp.join("themes");
    let roots = Roots {
        own: Some(own.clone()),
        share: tmp.join("share"),
    };
    let said = install_into(
        &entry(dir, &commit),
        &roots,
        &own,
        &tmp.join("cache"),
        false,
        false,
    )
    .unwrap();
    assert!(said.contains("installed harbor-dusk"), "{said}");
    let t = own.join("harbor-dusk");
    let report = std::fs::read_to_string(t.join(".import/report.txt")).unwrap();
    (t, report)
}

/// ADR 0420: a preview that is a brand wordmark (its band hash near a
/// known mark's) is left out as a brand wallpaper, as a wallpaper would
/// be; the theme keeps its own picture, which the switcher shows instead
/// (ADR 0404), as for a theme of Simurvan's, which ships no preview.
#[test]
fn a_brand_preview_is_left_out_and_the_card_shows_the_theme_picture() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    std::fs::create_dir_all(dir.join("backgrounds")).unwrap();
    std::fs::write(dir.join("colors.toml"), PALETTE).unwrap();
    std::fs::write(dir.join("backgrounds/1-quiet.png"), png_still()).unwrap();
    let mark = brand::Marks::known().hashes[0];
    std::fs::write(dir.join("preview.png"), picture_of(&mark)).unwrap();
    let (t, report) = install_repo(tmp.path(), &dir);
    assert!(!t.join("preview.png").exists(), "the brand preview is kept");
    assert!(t.join("wallpapers/1-quiet.png").is_file());
    assert!(
        report.contains("preview.png: brand wallpaper"),
        "not said:\n{report}"
    );
    assert_eq!(simurvan_theme::preview_in(&t), None);
}

/// ADR 0420: a theme one of whose pictures is left out as a brand
/// wallpaper (here by its name, never fetched) loses its preview too,
/// however ordinary the preview's own pixels: a preview is a picture of
/// the desktop and would show that wallpaper. Its other picture stays.
#[test]
fn a_preview_of_a_theme_with_a_brand_wallpaper_is_left_out() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    let n: String = [0x6f_u8, 0x6d, 0x61, 0x72, 0x63, 0x68, 0x79]
        .iter()
        .map(|b| char::from(*b))
        .collect();
    std::fs::create_dir_all(dir.join("backgrounds")).unwrap();
    std::fs::write(dir.join("colors.toml"), PALETTE).unwrap();
    std::fs::write(dir.join(format!("backgrounds/1-{n}.png")), png_still()).unwrap();
    std::fs::write(dir.join("backgrounds/2-quiet.jpg"), b"\xff\xd8\xff\xe0jpeg").unwrap();
    std::fs::write(dir.join("preview.png"), png_still()).unwrap();
    let (t, report) = install_repo(tmp.path(), &dir);
    assert!(!t.join("preview.png").exists(), "the preview is kept");
    let kept: Vec<_> = std::fs::read_dir(t.join("wallpapers"))
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    assert_eq!(kept.len(), 1, "{kept:?}");
    assert!(kept[0].ends_with("-quiet.jpg"), "{kept:?}");
    for left in [
        format!("backgrounds/1-{n}.png: brand wallpaper"),
        format!("preview.png: {}", brand::PREVIEW_WHY),
    ] {
        assert!(report.contains(&left), "{left} not said:\n{report}");
    }
}

/// Greptile on #519: a JPEG wider than a still may be (ADR 0421) is never
/// decoded for its band hash; one within the caps is.
#[test]
fn a_jpeg_over_the_still_caps_is_not_decoded_for_its_band_hash() {
    let jpeg = |w: u32, h: u32| {
        let img = image::RgbImage::from_fn(w, h, |x, _| {
            image::Rgb([u8::try_from(x % 251).unwrap(), 90, 160])
        });
        let mut out = std::io::Cursor::new(Vec::new());
        img.write_to(&mut out, image::ImageFormat::Jpeg).unwrap();
        out.into_inner()
    };
    assert!(band_hash(&jpeg(400, 200)).is_some());
    let wide = jpeg(simurvan_theme::still::MAX_SIDE + 1, 64);
    assert!(band_hash(&wide).is_none());
}
