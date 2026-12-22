//! `cedar-v100` as far as it goes without touching the scanner: USB is not opened here, as there may be one plugged in.

use std::process::{Command, Output};

fn cedar_v100(command: &str) -> Output {
    Command::new(env!("CARGO_BIN_EXE_cedar-v100")).args(command.split_whitespace()).output().unwrap()
}

#[test]
fn a_wrong_command_says_so_and_does_not_scan() {
    let good = "scan --source film --ppi 1200 --type color48 --area 5,49,23,35 --out /none/a.tif";
    let with = |a: &str, b: &str| {
        assert!(good.contains(a));
        good.replace(a, b)
    };
    let cases = [
        (String::new(), "usage"),
        ("scann".into(), "usage"),
        (with("--ppi 1200", ""), "--ppi"),
        (with("--ppi 1200", "--ppi 1200 --ppi 300"), "--ppi"),
        (with("1200", "many"), "--ppi"),
        (with("film", "slide"), "--source"),
        (with("color48", "color"), "--type"),
        (with("5,49,23,35", "5,49,23"), "--area"),
        (with("5,49,23,35", "5,49,x,35"), "--area"),
        (with("--out", "--output"), "--output"),
        (format!("{good} --out"), "--out"),
        // Outside the film window, and more than the motor gives on the glass.
        (with("5,49,23,35", "20,49,23,35"), "area"),
        (with("--source film --ppi 1200", "--source glass --ppi 6400"), "6400"),
    ];
    for (command, says) in cases {
        let o = cedar_v100(&command);
        let error = String::from_utf8(o.stderr).unwrap();
        assert_eq!(o.status.code(), Some(2), "'{command}' says {error}");
        assert!(error.contains(says), "'{command}' says {error}");
        assert!(o.stdout.is_empty());
    }
}

#[test]
fn where_it_cannot_be_saved_is_known_before_scanning() {
    let here = std::env::current_exe().unwrap();
    for path in ["/none/such/a.tif", here.to_str().unwrap()] {
        let o = cedar_v100(&format!("scan --source film --ppi 1200 --type color48 --area 5,49,23,35 --out {path}"));
        assert_eq!(o.status.code(), Some(6), "{}", String::from_utf8_lossy(&o.stderr));
    }
}

/// The whole width of the glass at 1200 ppi: a right command that this driver does not take. A window that runs the program
/// tells it from a wrong one by the code.
#[test]
fn too_wide_for_the_resolution_has_its_own_code() {
    let at = |ppi: u32| {
        cedar_v100(&format!("scan --source glass --ppi {ppi} --type color24 --area 0,0,215.9,297.18 --out /none/a.tif"))
    };
    for ppi in [1200, 2400, 3200] {
        let o = at(ppi);
        let said = String::from_utf8_lossy(&o.stderr);
        assert_eq!(o.status.code(), Some(8), "{ppi} ppi: {said}");
        assert!(said.contains(&format!("{ppi} ppi")) && said.contains("narrower"), "{said}");
    }
    // at 600 it does go: what stops it is where it would be saved
    assert_eq!(at(600).status.code(), Some(6), "{}", String::from_utf8_lossy(&at(600).stderr));
}
