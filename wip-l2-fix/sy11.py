import shutil
from common import patch, W

shutil.copy('/workspace/work/os/l2-fix/interrupt.rs', W + 'crates/simurvan-system/src/interrupt.rs')

patch('Cargo.toml', [
    ('tempfile = "3"\n', 'tempfile = "3"\nsignal-hook = "0.3"\n'),
])
patch('crates/simurvan-system/Cargo.toml', [
    ('serde_json.workspace = true\nthiserror.workspace = true\n',
     'serde_json.workspace = true\nsignal-hook.workspace = true\nthiserror.workspace = true\n'),
])
patch('crates/simurvan-system/src/lib.rs', [
    ('pub mod hardware_rows;\npub mod input;\n',
     'pub mod hardware_rows;\npub mod input;\nmod interrupt;\n'),
])
patch('crates/simurvan-system/src/update.rs', [
    ('''    } = *p;
    boot::backup(m)?;

    let mut j = Entry {''',
     '''    } = *p;
    boot::backup(m)?;
    // From the journal to the verdict, Ctrl+C or a stop does not cut the
    // update off half checked (audit SY-11).
    let deferred = crate::interrupt::defer();

    let mut j = Entry {'''),
    ('''    let code = if opts.state_only {
        0
    } else {
        pacman_with_kept(m, &mut j, &skip_snap_pac, installs)?
    };

    settle(
        m,
        &mut j,
        Settle {
            pre,
            code,
            keep: opts.keep_snapshots,
            before,
            upgrade: opts.add.is_empty() && !opts.state_only,
            had,
            held_back,
        },
    )
}''',
     '''    let code = if opts.state_only {
        0
    } else {
        pacman_with_kept(m, &mut j, &skip_snap_pac, installs)?
    };
    let early = deferred.noted();
    if let Some(sig) = early {
        eprintln!(
            "simurvan: {} received; pacman has finished, so this update is checked and kept or undone first (stopping now would leave the system unchecked until the next boot)",
            crate::interrupt::name(sig)
        );
    }

    let verdict = settle(
        m,
        &mut j,
        Settle {
            pre,
            code,
            keep: opts.keep_snapshots,
            before,
            upgrade: opts.add.is_empty() && !opts.state_only,
            had,
            held_back,
        },
    );
    if early.is_none()
        && let Some(sig) = deferred.noted()
    {
        eprintln!(
            "simurvan: {} received while the update was being checked; it was finished first",
            crate::interrupt::name(sig)
        );
    }
    verdict
}'''),
    ('''    let pre = snapper::create_pre(&m.exec, description)?;
    let mut all = vec!["SNAP_PAC_SKIP=y", "pacman"];
    all.extend(args);
    let ran = m.exec.live("env", &all);''',
     '''    let pre = snapper::create_pre(&m.exec, description)?;
    // The post snapshot too, whatever Ctrl+C says meanwhile (audit SY-11).
    let _deferred = crate::interrupt::defer();
    let mut all = vec!["SNAP_PAC_SKIP=y", "pacman"];
    all.extend(args);
    let ran = m.exec.live("env", &all);'''),
    ('''    let desktop = present_desktop(m);
    if let Err(e) = crate::modules::stash_for(m, installs) {
        let _ = crate::modules::unstash(m);
        return Err(e);
    }
    let ran = m.exec.live("pacman", pacman_args);''',
     '''    let desktop = present_desktop(m);
    // The kept modules go back and the new kernel files are copied,
    // whatever Ctrl+C says meanwhile (audit SY-11).
    let _deferred = crate::interrupt::defer();
    if let Err(e) = crate::modules::stash_for(m, installs) {
        let _ = crate::modules::unstash(m);
        return Err(e);
    }
    let ran = m.exec.live("pacman", pacman_args);'''),
])
print('sy11 applied')
