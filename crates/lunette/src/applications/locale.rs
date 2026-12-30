//! The message locale, as the Desktop Entry Specification matches it against localised keys.

/// The key suffixes a locale accepts, best first.
#[derive(Debug, Default)]
pub(super) struct Locale {
    suffixes: Vec<String>,
}

impl Locale {
    /// Reads a locale of the form `lang_COUNTRY.ENCODING@MODIFIER`. The encoding takes no part in
    /// matching. `C`, `POSIX`, and an empty value accept no localised key.
    pub(super) fn parse(value: &str) -> Self {
        let (value, modifier) = match value.split_once('@') {
            Some((value, modifier)) => (value, Some(modifier)),
            None => (value, None),
        };
        let value = value
            .split_once('.')
            .map_or(value, |(value, _encoding)| value);
        if matches!(value, "" | "C" | "POSIX") {
            return Self::default();
        }
        let (language, country) = match value.split_once('_') {
            Some((language, country)) => (language, Some(country)),
            None => (value, None),
        };

        let mut suffixes = Vec::with_capacity(4);
        if let (Some(country), Some(modifier)) = (country, modifier) {
            suffixes.push(format!("{language}_{country}@{modifier}"));
        }
        if let Some(country) = country {
            suffixes.push(format!("{language}_{country}"));
        }
        if let Some(modifier) = modifier {
            suffixes.push(format!("{language}@{modifier}"));
        }
        suffixes.push(language.to_owned());
        Self { suffixes }
    }

    /// How well a key's suffix matches, where lower is better and `None` is the plain key.
    /// Answers `None` for a suffix the locale does not accept.
    pub(super) fn rank(&self, suffix: Option<&str>) -> Option<usize> {
        match suffix {
            Some(suffix) => self.suffixes.iter().position(|accepted| accepted == suffix),
            None => Some(self.suffixes.len()),
        }
    }
}

#[cfg(test)]
mod tests {
    use pretty_assertions::assert_eq;

    use super::*;

    #[test]
    fn suffixes_follow_the_specification_fallback() {
        assert_eq!(
            Locale::parse("sr_YU.UTF-8@Latn").suffixes,
            ["sr_YU@Latn", "sr_YU", "sr@Latn", "sr"],
        );
        assert_eq!(Locale::parse("de_DE.UTF-8").suffixes, ["de_DE", "de"]);
        assert_eq!(Locale::parse("ca@valencia").suffixes, ["ca@valencia", "ca"]);
        for unlocalised in ["", "C", "C.UTF-8", "POSIX"] {
            assert_eq!(Locale::parse(unlocalised).suffixes, Vec::<String>::new());
        }
    }
}
