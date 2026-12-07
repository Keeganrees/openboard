uniffi::setup_scaffolding!();

pub mod agent;
mod base64;
pub mod cli;
mod db;
mod error;
mod model;
pub mod previous;
mod search;
mod store;
mod transfer;

pub use error::CoreError;
pub use model::{
    Cycle, Design, Lane, Module, NewProject, Note, NoteImage, Pin, PinKind, Priority, Project, TaskChange, TaskItem,
    TaskKind, TaskLabel, TaskStatus, ThemeMode,
};
pub use search::SearchResults;
pub use store::ProjectStore;
pub use transfer::{ImportMode, ImportSummary};

/// The `openboard` command, for the app's executable when it starts under that name.
#[uniffi::export]
pub fn run_command_line(arguments: Vec<String>) -> i32 {
    cli::run(arguments)
}
