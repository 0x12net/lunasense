//! Topic templates: text with `{name}` placeholders.

/// A topic template, `{host}` already replaced. The other placeholders are
/// replaced by identifiers, which contain no '{', '/' or wildcard.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Template(String);

/// A placeholder that must be in the template, with the reason.
pub struct Required<'a> {
    pub name: &'a str,
    pub reason: &'a str,
}

impl Template {
    /// Checks the template of the option `key`: only the `allowed`
    /// placeholders, all the `required` ones, and a valid topic.
    pub fn parse(
        key: &str,
        value: &str,
        host: &str,
        allowed: &[&str],
        required: &[Required],
    ) -> Result<Template, String> {
        let error = |reason: String| Err(format!("{key} '{value}' {reason}"));

        let mut rest = value;
        while let Some(start) = rest.find(['{', '}']) {
            if rest[start..].starts_with('}') {
                return error(String::from("has a '}' without '{'"));
            }
            let Some(end) = rest[start..].find('}') else {
                return error(String::from("has a '{' without '}'"));
            };
            let name = &rest[start + 1..start + end];
            if !allowed.contains(&name) {
                let list: Vec<String> = allowed.iter().map(|name| format!("{{{name}}}")).collect();
                return error(format!(
                    "has an unknown placeholder {{{name}}}, use {}",
                    list.join(", ")
                ));
            }
            rest = &rest[start + end + 1..];
        }
        for required in required {
            if !value.contains(&format!("{{{}}}", required.name)) {
                return error(format!(
                    "must contain {{{}}}: {}",
                    required.name, required.reason
                ));
            }
        }

        if value.starts_with('$') {
            return error(String::from(
                "must not start with '$', reserved for the broker topics",
            ));
        }
        if value.contains(['#', '+', '\0']) {
            return error(String::from("must not contain the wildcards '#' and '+'"));
        }
        if value.split('/').any(str::is_empty) {
            return error(String::from(
                "must not start or end with '/' or contain '//'",
            ));
        }

        Ok(Template(value.replace("{host}", host)))
    }

    /// The topic with the placeholders replaced by their `values`.
    pub fn render(&self, values: &[(&str, &str)]) -> String {
        values.iter().fold(self.0.clone(), |topic, (name, value)| {
            topic.replace(&format!("{{{name}}}"), value)
        })
    }

    /// The template, `{host}` replaced.
    #[cfg(test)]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ALLOWED: &[&str] = &["host", "sensor", "class", "id"];
    const REQUIRED: &[Required] = &[Required {
        name: "id",
        reason: "values need their own topic",
    }];

    fn parse(value: &str) -> Result<Template, String> {
        Template::parse("topic", value, "pc", ALLOWED, REQUIRED)
    }

    #[test]
    fn placeholders_are_replaced() {
        let template = parse("lunasense/{host}/{class}/{id}").unwrap();
        assert_eq!("lunasense/pc/{class}/{id}", template.as_str());
        assert_eq!(
            "lunasense/pc/none/cpu_user",
            template.render(&[("sensor", "cpu"), ("class", "none"), ("id", "cpu_user")])
        );

        let template = parse("home/{host}-{sensor}/{id}").unwrap();
        assert_eq!(
            "home/pc-cpu/cpu_user",
            template.render(&[("sensor", "cpu"), ("class", "none"), ("id", "cpu_user")])
        );
    }

    #[test]
    fn invalid_templates_are_rejected() {
        for (value, reason) in [
            ("lunasense/{host}", "must contain {id}"),
            ("lunasense/{name}/{id}", "unknown placeholder {name}"),
            ("lunasense/{id", "'{' without '}'"),
            ("lunasense/id}", "'}' without '{'"),
            ("lunasense/{}/{id}", "unknown placeholder {}"),
            ("$SYS/{id}", "'$'"),
            ("a/#/{id}", "wildcards"),
            ("a/+/{id}", "wildcards"),
            ("/a/{id}", "'//'"),
            ("a//{id}", "'//'"),
            ("a/{id}/", "'//'"),
        ] {
            let error = parse(value).err().unwrap_or_else(|| panic!("{value}"));
            assert!(error.starts_with(&format!("topic '{value}'")), "{error}");
            assert!(error.contains(reason), "{value}: {error}");
        }
    }
}
