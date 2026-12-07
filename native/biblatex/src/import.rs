use std::collections::{BTreeMap, HashMap, HashSet};

use biblatex::{Field, RawBibliography, RawChunk, RawEntry};

use crate::reference::Reference;

#[cfg(test)]
pub(crate) fn parse(source: &str) -> Result<Vec<Reference>, String> {
  parse_entries(source, false)
}

pub(crate) fn parse_entries(source: &str, allow_duplicate_keys: bool) -> Result<Vec<Reference>, String> {
  let bibliography = parse_raw(source)?;
  let macros = abbreviations(bibliography.abbreviations);
  let mut keys = HashSet::new();
  bibliography
    .entries
    .into_iter()
    .map(|entry| {
      let key = entry.v.key.v;
      if !allow_duplicate_keys && !keys.insert(key) {
        return Err(format!("Duplicate citation key {key:?}."));
      }
      reference(source, entry.v, &macros).map_err(|message| format!("Entry {key:?}: {message}"))
    })
    .collect()
}

pub(super) fn abbreviations(pairs: Vec<biblatex::Pair<'_>>) -> HashMap<String, Field<'_>> {
  pairs
    .into_iter()
    .map(|pair| (pair.key.v.to_ascii_lowercase(), pair.value.v))
    .collect()
}

pub(super) fn reference(
  source: &str,
  entry: RawEntry<'_>,
  macros: &HashMap<String, Field<'_>>,
) -> Result<Reference, String> {
  if !source[entry.kind.span.end..].trim_start().starts_with('{') {
    return Err("Expected opening brace.".into());
  }
  let key = entry.key.v;
  if key.is_empty() {
    return Err("Missing citation key.".into());
  }
  let mut fields = BTreeMap::new();
  for field in entry.fields {
    let name = field.key.v.to_ascii_lowercase();
    let value = expand_field(&field.value.v, macros).map_err(|error| format!("Field {name:?}: {error}"))?;
    if fields.insert(name.clone(), value).is_some() {
      return Err(format!("Duplicate field {name:?}."));
    }
  }
  Ok(Reference {
    citation_key: key.to_owned(),
    entry_type: entry.kind.v.to_ascii_lowercase(),
    fields,
  })
}

pub(crate) fn parse_raw(source: &str) -> Result<RawBibliography<'_>, String> {
  RawBibliography::parse(source).map_err(|error| format!("{} at byte {}.", error.kind, error.span.start))
}

pub(crate) fn expand_field(field: &Field<'_>, macros: &HashMap<String, Field<'_>>) -> Result<String, String> {
  let mut expression = String::from("{");
  let mut frames = vec![(None, field.iter())];
  let mut active_macros = HashSet::new();

  // Keep expansion frames on the heap so long chains of macros fit.
  while let Some((name, chunks)) = frames.last_mut() {
    let Some(chunk) = chunks.next() else {
      if let Some(name) = name {
        active_macros.remove(name);
      }
      frames.pop();
      continue;
    };

    match chunk.v {
      RawChunk::Normal(value) => {
        if !has_balanced_groups(value) {
          return Err(format!("Unbalanced braces at byte {}.", chunk.span.start));
        }
        expression.push_str(value);
      }
      RawChunk::Abbreviation(name) => {
        let normalized = name.to_ascii_lowercase();
        if let Some((name, value)) = macros.get_key_value(&normalized) {
          if !active_macros.insert(name) {
            return Err(format!("Circular string macro {name:?}."));
          }
          frames.push((Some(name), value.iter()));
        } else if let Some(month) = month_macro(&normalized) {
          expression.push_str(month);
        } else {
          return Err(format!("Undefined string macro {name:?}."));
        }
      }
    }
  }
  expression.push('}');
  Ok(expression)
}

// Quoted literals can reach the raw parser with unbalanced groups.
fn has_balanced_groups(value: &str) -> bool {
  let mut chars = value.chars();
  let mut depth = 0usize;
  while let Some(character) = chars.next() {
    match character {
      '\\' => {
        chars.next();
      }
      '{' => depth += 1,
      '}' if depth == 0 => return false,
      '}' => depth -= 1,
      _ => {}
    }
  }
  depth == 0
}

pub(crate) const MONTH_NAMES: [&str; 12] = [
  "January",
  "February",
  "March",
  "April",
  "May",
  "June",
  "July",
  "August",
  "September",
  "October",
  "November",
  "December",
];

fn month_macro(name: &str) -> Option<&'static str> {
  MONTH_NAMES
    .into_iter()
    .find(|month| month[..3].eq_ignore_ascii_case(name))
}

#[cfg(test)]
mod tests {
  use super::parse;

  #[test]
  fn preserves_explicit_fields_and_expands_macros() {
    let references = parse(
      r#"
            @string{prefix = "Gödel’s "}
            @string{label = PREFIX # "{System T}"}
            @TypeSystem{GoedelT,
                Title = label # " and primitive recursion",
                author = {Gödel, Kurt},
                Extra = {$\lambda$-calculus},
                note = "",
                year = 2026,
                month = JAN,
                crossref = {ProofTheory},
                xdata = {LogicNotes}
            }
            @xdata{LogicNotes, title = {Notes on logic}}
            @book{goedelt,}
            "#,
    )
    .unwrap();
    assert_eq!(references.len(), 3);
    let reference = &references[0];
    assert_eq!(reference.citation_key, "GoedelT");
    assert_eq!(reference.entry_type, "typesystem");
    assert_eq!(
      reference.fields["title"],
      "{Gödel’s {System T} and primitive recursion}"
    );
    assert_eq!(reference.fields["author"], "{Gödel, Kurt}");
    assert_eq!(reference.fields["extra"], r"{$\lambda$-calculus}");
    assert_eq!(reference.fields["note"], "{}");
    assert_eq!(reference.fields["year"], "{2026}");
    assert_eq!(reference.fields["month"], "{January}");
    assert_eq!(reference.fields["crossref"], "{ProofTheory}");
    assert_eq!(reference.fields["xdata"], "{LogicNotes}");
    assert_eq!(references[1].entry_type, "xdata");
    assert_eq!(references[2].citation_key, "goedelt");
  }

  #[test]
  fn rejects_invalid_entries() {
    assert!(parse("@book{k, title = {unfinished}").is_err());
    assert!(parse("@book\"SystemT, title = {System T}}").is_err());
    assert!(
      parse("@book{k,} @book{k,}")
        .unwrap_err()
        .contains("Duplicate citation key")
    );
    assert!(
      parse("@book{k,Title={a}, title={b}}")
        .unwrap_err()
        .contains("Duplicate field")
    );
    assert!(parse("@book{,}").unwrap_err().contains("Missing citation key"));
    assert!(
      parse("@book{k, title = \"unclosed {group\"}")
        .unwrap_err()
        .contains("Unbalanced braces")
    );
  }

  #[test]
  fn rejects_undefined_and_circular_macros() {
    let err = parse("@book{k,title=missing}").unwrap_err();
    assert!(err.contains("Undefined string macro"));
    let err = parse("@string{a=b} @string{b=a} @book{k,title=a}").unwrap_err();
    assert!(err.contains("Circular string macro"));
  }
}
