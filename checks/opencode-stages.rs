use std::{
    env, fs, io,
    path::{Path, PathBuf},
};

mod process {
    use std::io;

    include!("process_alive.rs");
}

#[allow(dead_code)]
mod staging;

mod stages {
    #[cfg(target_os = "linux")]
    use std::path::PathBuf;
    use std::{fs, path::Path};

    include!("stages.rs");
}

fn create_stage(root: &Path, name: &str) -> io::Result<PathBuf> {
    let directory = root.join(name);
    fs::create_dir(&directory)?;
    let binary = directory.join("opencode-cli");
    fs::write(&binary, name)?;
    Ok(binary)
}

fn main() -> io::Result<()> {
    let scratch = PathBuf::from(env::args_os().nth(1).expect("scratch directory"));
    let cli_root = scratch.join("opencode-cli-stages");
    fs::create_dir(&cli_root)?;
    let version = "2.5.1+1af0071";
    let stage = stages::stage_name(version);
    let older = format!("{stage}-6b5b6769d9c0");
    let newer = format!("{stage}-19451e261aab");
    let pid = std::process::id();

    let current_name = format!("{}-f0a64de5c3b2", stages::stage_name("2.5.2"));
    let current = create_stage(&cli_root, &current_name)?;
    for name in [&stage, &older, &newer] {
        create_stage(&cli_root, name)?;
    }
    let other_arch = if cfg!(target_arch = "aarch64") {
        "x64"
    } else {
        "arm64"
    };
    let (version_name, _) = stage.rsplit_once('-').expect("stage architecture");
    let unrelated = [
        format!("{}-6b5b6769d9c0", stages::stage_name("2.5.1+1af00710")),
        format!("{stage}0-6b5b6769d9c0"),
        format!("{version_name}-{other_arch}-6b5b6769d9c0"),
    ];
    for name in &unrelated {
        create_stage(&cli_root, name)?;
    }
    let foreign = cli_root.join("foreign-file");
    fs::write(&foreign, "user-owned file")?;
    // PID 0 is not a running peer.
    let expired = [
        ".stage-tmp-0-0",
        ".stage-tmp-0-0.lock",
        ".stage-tmp-0-1.lock",
    ];
    for name in expired {
        fs::write(cli_root.join(name), "expired")?;
    }

    // The executable lives in the mock Nix store, outside cli_root, like a wrapper's exec target.
    stages::clean_stages(&current, Some(version), pid, true);
    for name in [&stage, &older, &newer] {
        assert_eq!(
            fs::read_to_string(cli_root.join(name).join("opencode-cli"))?,
            *name,
            "changed adopted stage {name}",
        );
    }
    for name in unrelated.iter().map(String::as_str).chain(expired) {
        assert!(
            !cli_root.join(name).exists(),
            "retained expired entry {name}"
        );
    }
    assert_eq!(fs::read_to_string(&current)?, current_name);
    assert_eq!(fs::read_to_string(&foreign)?, "user-owned file");

    // Without adoption, the same version hint must not protect the old stages.
    stages::clean_stages(&current, Some(version), pid, false);
    for name in [&stage, &older, &newer] {
        assert!(
            !cli_root.join(name).exists(),
            "retained unadopted stage {name}"
        );
    }
    assert_eq!(fs::read_to_string(&current)?, current_name);
    assert_eq!(fs::read_to_string(&foreign)?, "user-owned file");

    // If Linux sees an exact stage, use it rather than the version fallback.
    #[cfg(target_os = "linux")]
    {
        let staged_root = scratch.join("opencode-stage-fixture");
        let current = create_stage(&staged_root, &current_name)?;
        create_stage(&staged_root, &older)?;
        stages::clean_stages(&current, Some(version), pid, true);
        assert!(
            staged_root.join("exact-stage/opencode-cli").is_file(),
            "removed adopted executable"
        );
        assert!(
            !staged_root.join(&older).exists(),
            "used version fallback despite an exact stage"
        );
        assert_eq!(fs::read_to_string(&current)?, current_name);
    }
    Ok(())
}
