mod stages;

use stages::{clean_stages, current_arch, kept_stages, stage_name};
use std::{env, fs, path::PathBuf};

fn main() -> std::io::Result<()> {
    let scratch = PathBuf::from(env::args_os().nth(1).expect("scratch directory"));
    let arch = current_arch();
    let other_arch = if arch == "arm64" { "x64" } else { "arm64" };
    let bundled_version = "2.5.1+b083f86";
    let adopted_version = "2.5.0";
    let current = stage_name(bundled_version, arch, Some("first-opencode"));
    let rebuilt = stage_name(bundled_version, arch, Some("second-opencode"));
    let adopted = stage_name(adopted_version, arch, Some("second-opencode"));
    let stale = stage_name("2.4.0", arch, Some("first-opencode"));
    let other = stage_name(bundled_version, other_arch, Some("first-opencode"));
    let near_match = stage_name("2.5.1+b083f860", arch, Some("first-opencode"));
    let legacy = stage_name(bundled_version, arch, None);

    assert_ne!(current, rebuilt, "same-version builds must stage separately");
    assert_ne!(current, other, "architectures must stage separately");

    for (index, running) in [None, Some(bundled_version), Some(adopted_version)].into_iter().enumerate() {
        let root = scratch.join(format!("opencode-stage-fixture-{index}"));
        fs::create_dir(&root)?;
        for stage in [&current, &rebuilt, &adopted, &stale, &other, &near_match, &legacy] {
            let directory = root.join(stage);
            fs::create_dir(&directory)?;
            fs::write(directory.join("opencode-cli"), stage)?;
        }
        fs::write(root.join("foreign-file"), "user-owned file")?;
        clean_stages(&root.join(&current).join("opencode-cli"), &kept_stages(bundled_version, running));
        for stage in [&current, &rebuilt, &legacy] {
            assert_eq!(fs::read_to_string(root.join(stage).join("opencode-cli"))?, *stage);
        }
        assert_eq!(root.join(&adopted).exists(), running == Some(adopted_version));
        for stage in [&stale, &other, &near_match] {
            assert!(!root.join(stage).exists(), "unrelated stage survived: {stage}");
        }
        assert_eq!(fs::read_to_string(root.join("foreign-file"))?, "user-owned file");
    }
    Ok(())
}
