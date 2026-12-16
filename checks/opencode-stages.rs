use std::{env, fs, path::PathBuf, process};

mod stages {
    use std::path::Path;
    #[cfg(target_os = "linux")]
    use std::{fs, path::PathBuf};

    include!("stages.rs");

    pub(super) fn keeps(root: &Path, version: &str, pid: u32, name: &str) -> bool {
        adopted_stage_keep(root, Some(version), pid).is_some_and(|keep| keep.matches(name))
    }
}

fn main() -> std::io::Result<()> {
    let scratch = PathBuf::from(env::args_os().nth(1).expect("scratch directory"));
    let cli_root = scratch.join("opencode-cli-stages");
    fs::create_dir(&cli_root)?;
    let version = "2.5.1+1af0071";
    let stage = stages::stage_name(version);
    let older = format!("{stage}-6b5b6769d9c0");
    let newer = format!("{stage}-19451e261aab");
    let pid = process::id();

    // The test executable lives outside cli_root, as a wrapper's exec target does.
    for name in [&stage, &older, &newer] {
        assert!(stages::keeps(&cli_root, version, pid, name), "dropped possible adopted stage {name}");
    }
    let other_arch = if cfg!(target_arch = "aarch64") { "x64" } else { "arm64" };
    for name in [format!("{stage}0-6b5b6769d9c0"), format!("{version}-{other_arch}-6b5b6769d9c0")] {
        assert!(!stages::keeps(&cli_root, version, pid, &name), "retained unrelated stage {name}");
    }

    // If Linux sees an exact stage, use it rather than the version fallback.
    #[cfg(target_os = "linux")]
    {
        let staged_root = scratch.join("opencode-stage-fixture");
        assert!(stages::keeps(&staged_root, version, pid, "exact-stage"));
        assert!(!stages::keeps(&staged_root, version, pid, &older));
    }
    Ok(())
}
