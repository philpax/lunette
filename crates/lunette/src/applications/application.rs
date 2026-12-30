//! The record a desktop entry becomes.

use crate::lua::declarations::record;

record! {
    /// An application that a desktop entry describes.
    struct Application {
        /// The desktop file id, without `.desktop`.
        id: String,
        /// The entry's name in the session's locale.
        name: String,
        /// The program and its arguments, with the field codes removed.
        argv: Vec<String>,
        categories: Vec<String>,
        /// Whether the program expects to run in a terminal.
        terminal: bool,
        /// The working directory the entry asks for.
        directory: Option<String>,
    }
}

impl Clone for Application {
    fn clone(&self) -> Self {
        Self {
            id: self.id.clone(),
            name: self.name.clone(),
            argv: self.argv.clone(),
            categories: self.categories.clone(),
            terminal: self.terminal,
            directory: self.directory.clone(),
        }
    }
}
