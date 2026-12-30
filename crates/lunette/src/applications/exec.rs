//! Turns an `Exec` value into a program and its arguments.
//!
//! Double quotes follow the Desktop Entry Specification. Outside them, a backslash and single
//! quotes behave as in a shell, which is how GLib reads the entries that rely on either.

use std::{error, fmt, str::Chars};

/// Why an `Exec` value names no command.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum ExecError {
    UnterminatedQuote,
    TrailingBackslash,
    /// A `%` sequence the specification does not define, which makes the command line invalid.
    FieldCode(Option<char>),
    Empty,
}

impl fmt::Display for ExecError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::UnterminatedQuote => formatter.write_str("exec: a quote is not closed"),
            Self::TrailingBackslash => formatter.write_str("exec: a backslash ends the line"),
            Self::FieldCode(Some(code)) => write!(formatter, "exec: unknown field code %{code}"),
            Self::FieldCode(None) => formatter.write_str("exec: a % ends the line"),
            Self::Empty => formatter.write_str("exec: the command is empty"),
        }
    }
}

impl error::Error for ExecError {}

/// Splits `exec` into arguments, expanding `%c` to `name` and `%%` to `%`, and removing every
/// other field code. A launch passes no files or URLs.
pub(super) fn command_line(exec: &str, name: &str) -> Result<Vec<String>, ExecError> {
    let mut line = Line {
        rest: exec.chars(),
        name,
        arguments: Vec::new(),
        argument: Argument::default(),
    };
    while let Some(character) = line.rest.next() {
        match character {
            ' ' | '\t' | '\n' => line.end_argument(),
            '"' => line.double_quoted()?,
            '\'' => line.single_quoted()?,
            '\\' => {
                let escaped = line.rest.next().ok_or(ExecError::TrailingBackslash)?;
                line.argument.text.push(escaped);
            }
            '%' => line.field_code()?,
            other => line.argument.text.push(other),
        }
    }
    line.end_argument();

    if line.arguments.first().is_none_or(String::is_empty) {
        return Err(ExecError::Empty);
    }
    Ok(line.arguments)
}

/// The argument being read.
#[derive(Default)]
struct Argument {
    text: String,
    quoted: bool,
    /// A field code was removed from it, so an empty remainder is no argument.
    dropped: bool,
}

struct Line<'a> {
    rest: Chars<'a>,
    name: &'a str,
    arguments: Vec<String>,
    argument: Argument,
}

impl Line<'_> {
    fn end_argument(&mut self) {
        let argument = std::mem::take(&mut self.argument);
        if !argument.text.is_empty() || (argument.quoted && !argument.dropped) {
            self.arguments.push(argument.text);
        }
    }

    fn double_quoted(&mut self) -> Result<(), ExecError> {
        self.argument.quoted = true;
        loop {
            match self.rest.next().ok_or(ExecError::UnterminatedQuote)? {
                '"' => return Ok(()),
                '\\' => match self.rest.next().ok_or(ExecError::UnterminatedQuote)? {
                    escaped @ ('"' | '`' | '$' | '\\') => self.argument.text.push(escaped),
                    other => {
                        self.argument.text.push('\\');
                        self.argument.text.push(other);
                    }
                },
                '%' => self.field_code()?,
                other => self.argument.text.push(other),
            }
        }
    }

    fn single_quoted(&mut self) -> Result<(), ExecError> {
        self.argument.quoted = true;
        loop {
            match self.rest.next().ok_or(ExecError::UnterminatedQuote)? {
                '\'' => return Ok(()),
                '%' => self.field_code()?,
                other => self.argument.text.push(other),
            }
        }
    }

    /// Reads the character after a `%`.
    fn field_code(&mut self) -> Result<(), ExecError> {
        match self.rest.next() {
            Some('%') => self.argument.text.push('%'),
            Some('c') => self.argument.text.push_str(self.name),
            // The last six are deprecated, and the specification has them removed.
            Some('f' | 'F' | 'u' | 'U' | 'i' | 'k' | 'd' | 'D' | 'n' | 'N' | 'v' | 'm') => {
                self.argument.dropped = true;
            }
            other => return Err(ExecError::FieldCode(other)),
        }
        Ok(())
    }
}

#[cfg(test)]
#[expect(
    clippy::expect_used,
    reason = "a failed expectation is how a test reports a failure; the ban is on production code"
)]
mod tests {
    use pretty_assertions::assert_eq;
    use proptest::prelude::*;

    use super::*;

    fn split(exec: &str) -> Vec<String> {
        command_line(exec, "Some Editor").expect("a command line")
    }

    #[test]
    fn field_codes_are_removed_or_expanded() {
        assert_eq!(split("editor %U"), ["editor"]);
        assert_eq!(
            split("editor %i --title=%c --file=%f %d 100%% %k"),
            ["editor", "--title=Some Editor", "--file=", "100%"],
        );
        assert_eq!(split(r#"editor "%f" """#), ["editor", ""]);
    }

    #[test]
    fn quotes_hold_reserved_characters() {
        assert_eq!(
            split(r#""/opt/Some Editor/run" "a \"b\" \$c \\ \d" --x="y z""#),
            ["/opt/Some Editor/run", r#"a "b" $c \ \d"#, "--x=y z",],
        );
        assert_eq!(split(r"wine C:\\a\ b.lnk"), ["wine", r"C:\a b.lnk"]);
        assert_eq!(split("sh -c 'echo \"$1\"'"), ["sh", "-c", "echo \"$1\""]);
    }

    #[test]
    fn invalid_command_lines_are_refused() {
        for (exec, error) in [
            (r#"editor "open"#, ExecError::UnterminatedQuote),
            ("editor 'open", ExecError::UnterminatedQuote),
            ("editor \\", ExecError::TrailingBackslash),
            ("editor %z", ExecError::FieldCode(Some('z'))),
            ("editor %", ExecError::FieldCode(None)),
            ("", ExecError::Empty),
            ("%U", ExecError::Empty),
            (r#""" --flag"#, ExecError::Empty),
        ] {
            assert_eq!(command_line(exec, "Some Editor"), Err(error), "{exec:?}");
        }
    }

    proptest! {
        #[test]
        fn quoting_by_the_specification_round_trips(
            arguments in proptest::collection::vec(any::<String>(), 0..5),
        ) {
            let mut exec = "program".to_owned();
            for argument in &arguments {
                exec.push_str(" \"");
                for character in argument.chars() {
                    match character {
                        '"' | '`' | '$' | '\\' => exec.push('\\'),
                        '%' => exec.push('%'),
                        _ => {}
                    }
                    exec.push(character);
                }
                exec.push('"');
            }
            let mut expected = vec!["program".to_owned()];
            expected.extend(arguments);
            prop_assert_eq!(command_line(&exec, "Name"), Ok(expected));
        }
    }
}
