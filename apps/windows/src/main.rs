#![windows_subsystem = "windows"]

use kiki_core as core;

mod app;
mod capture;
#[cfg(feature = "diagnostics")]
mod diagnostics;
mod editor;
mod graphics;
mod output;
mod pinned;
mod settings;
mod ui;

fn main() -> std::process::ExitCode {
    if let Err(error) = app::run() {
        app::show_error(&error.to_string());
        return std::process::ExitCode::FAILURE;
    }
    std::process::ExitCode::SUCCESS
}
