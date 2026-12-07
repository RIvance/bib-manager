use std::collections::HashMap;

use biblatex::RawBibliography;
use serde::Serialize;

use crate::{export, import, reference::Reference};

#[derive(Serialize)]
pub(crate) struct ImportReport {
  pub entries: Vec<Reference>,
  pub issues: Vec<ImportIssue>,
}

#[derive(Serialize)]
pub(crate) struct ImportIssue {
  pub line: usize,
  pub message: String,
}

// Index literal delimiters once. A missing closing brace in one field must not
// make every subsequent recovery attempt scan to the end of the file.
struct LiteralEnds {
  close: HashMap<usize, usize>,
}

impl LiteralEnds {
  fn new(source: &str) -> Self {
    let mut close = HashMap::new();
    let mut braces = Vec::new();
    let mut last_quote = None;
    let mut bytes = source.bytes().enumerate();
    while let Some((i, byte)) = bytes.next() {
      match byte {
        b'\\' => {
          bytes.next();
        }
        b'{' => braces.push(i),
        b'}' => {
          if let Some(open) = braces.pop() {
            close.insert(open, i);
          }
        }
        b'"' => {
          if let Some(open) = last_quote.replace(i) {
            close.insert(open, i);
          }
        }
        _ => {}
      }
    }
    Self { close }
  }

  // Frame a single directive. The upstream parser still checks all syntax.
  // Inside a braced field quotes and percent signs are ordinary characters.
  fn record_end(&self, source: &str, start: usize) -> usize {
    let rest = &source[start + 1..];
    let Some(header) = rest.find(['{', '"', '@', '%']) else {
      return source.len();
    };
    let kind = rest[..header].trim_end();
    let open = start + 1 + header;
    if !matches!(source.as_bytes()[open], b'{' | b'"') {
      return open;
    }
    let mut i = open + 1;
    if kind.eq_ignore_ascii_case("comment") {
      return source[i..].find('}').map_or(source.len(), |n| i + n + 1);
    }
    if !kind.eq_ignore_ascii_case("string") && !kind.eq_ignore_ascii_case("preamble") {
      // Citation keys may themselves contain @, quotes or braces.
      i += source[i..].len() - source[i..].trim_start().len();
      i += source[i..]
        .find(|c: char| c == ',' || c == '}' || c.is_whitespace())
        .unwrap_or(source.len() - i);
    }
    while let Some(n) = source[i..].find(['{', '}', '"', '%', '@']) {
      i += n;
      match source.as_bytes()[i] {
        b'}' => return i + 1,
        b'@' => return i,
        b'%' => i += source[i..].find('\n').unwrap_or(source.len() - i),
        _ => match self.close.get(&i) {
          Some(&end) => {
            // An unterminated quoted value may meet the opening quote of the next
            // entry's field. Retry at that header when the quote cannot finish this field.
            let literal = &source[i + 1..end];
            if source.as_bytes()[i] == b'"'
              && literal.trim_end().ends_with(['=', '#'])
              && !source[end + 1..].trim_start().starts_with([',', '}', '#', '%'])
              && let Some(n) = embedded_header(literal)
            {
              return i + 1 + n;
            }
            i = end + 1;
          }
          None => return next_start(source, i + 1).unwrap_or(source.len()),
        },
      }
    }
    source.len()
  }
}

fn embedded_header(text: &str) -> Option<usize> {
  text.match_indices('@').find_map(|(i, _)| {
    let rest = &text[i + 1..];
    let kind = rest.trim_start_matches(|c: char| c.is_alphanumeric() || c == '-' || c == '_');
    (kind.len() < rest.len() && kind.trim_start().starts_with('{')).then_some(i)
  })
}

fn next_start(source: &str, mut i: usize) -> Option<usize> {
  while let Some(n) = source[i..].find(['@', '%']) {
    i += n;
    if source.as_bytes()[i] == b'@' {
      return Some(i);
    }
    i += source[i..].find('\n')?;
  }
  None
}

pub(crate) fn recover(source: &str) -> ImportReport {
  let mut parts = Vec::new();
  let mut issues = Vec::new();
  let lines: Vec<_> = source.match_indices('\n').map(|(i, _)| i).collect();
  let line = |offset| 1 + lines.partition_point(|&i| i < offset);

  match RawBibliography::parse(source) {
    Ok(raw) => parts.push((0, source, raw)),
    Err(_) => {
      let ends = LiteralEnds::new(source);
      let mut cursor = 0;
      while let Some(start) = next_start(source, cursor) {
        cursor = ends.record_end(source, start);
        let part = &source[start..cursor];
        match RawBibliography::parse(part) {
          Ok(raw) => parts.push((start, part, raw)),
          Err(err) => {
            issues.push(ImportIssue {
              line: line(start),
              message: err.kind.to_string(),
            });
          }
        }
      }
    }
  }

  // Resolve forward references and shared macros across all surviving directives.
  let mut macros = HashMap::new();
  for (_, _, raw) in &mut parts {
    macros.extend(import::abbreviations(std::mem::take(&mut raw.abbreviations)));
  }
  let mut entries = Vec::new();
  for (offset, part, raw) in parts {
    for entry in raw.entries {
      let key = entry.v.key.v;
      let start = offset + entry.span.start;
      let result = import::reference(part, entry.v, &macros).and_then(|reference| {
        export::validated_fields(&reference)?;
        Ok(reference)
      });
      match result {
        Ok(entry) => entries.push(entry),
        Err(message) => issues.push(ImportIssue {
          line: line(start),
          message: format!("{key:?}: {message}"),
        }),
      }
    }
  }
  issues.sort_by_key(|issue| issue.line);
  ImportReport { entries, issues }
}

#[cfg(test)]
mod tests {
  use super::*;

  #[test]
  fn keeps_unrelated_records_and_file_wide_macros() {
    let src = r#"@book{first, title=topic}
@book{syntax, title {bad}}
@book{unknown, title=missing}
@book{duplicate, title={a}, Title={b}}
@string{broken = }
@book{depends, title=broken}
@book{first, title=topic}
@string{topic = "α"}
@book{last, custom = {value}}
"#;
    let report = recover(src);
    let keys: Vec<_> = report.entries.iter().map(|r| r.citation_key.as_str()).collect();
    assert_eq!(keys, ["first", "first", "last"]);
    assert_eq!(report.entries[0].fields["title"], "{α}");
    assert_eq!(report.entries[2].fields["custom"], "{value}");
    assert_eq!(
      report.issues.iter().map(|d| d.line).collect::<Vec<_>>(),
      [2, 3, 4, 5, 6]
    );
    assert!(report.issues[1].message.contains("missing"));
  }

  #[test]
  fn respects_literals_comments_and_adjacent_records() {
    let src = r#"% @book{ignored,}
@book{bad, title = }
@comment{ignore @book{commented,}}
@book{key@site, title={Literal % and
@book{example, title={Example}}}, note="Contact me@example.org",
custom={\{escaped\}}} @book{second,}
"#;
    let report = recover(src);
    assert_eq!(report.issues.len(), 1);
    assert_eq!(report.entries.len(), 2);
    assert_eq!(report.entries[0].citation_key, "key@site");
    assert!(report.entries[0].fields["title"].contains("@book{example"));
    assert_eq!(report.entries[1].citation_key, "second");
  }

  #[test]
  fn resumes_after_missing_delimiters_and_reports_a_truncated_tail() {
    for broken in [
      "@book{broken, title={unclosed",
      "@book{broken, title=\"unclosed",
      "@book{broken, title={missing outer brace}",
      "@book{broken,",
      "@book",
    ] {
      let src = format!("{broken}\n  @book{{good, title=\"kept\"}}\n@book{{truncated,");
      let report = recover(&src);
      assert_eq!(report.entries.len(), 1, "{broken}");
      assert_eq!(report.entries[0].citation_key, "good", "{broken}");
      assert_eq!(
        report.issues.iter().map(|d| d.line).collect::<Vec<_>>(),
        [1, 3],
        "{broken}"
      );
    }
  }

  #[test]
  fn a_failed_record_does_not_import_examples_in_its_fields() {
    let src = "@book{bad, title={Example:\n@misc{phantom,}}, missing = } @book{good,}";
    let report = recover(src);
    assert_eq!(report.issues.len(), 1);
    assert_eq!(report.entries.len(), 1);
    assert_eq!(report.entries[0].citation_key, "good");
  }

  #[test]
  fn an_unterminated_quote_can_precede_an_inline_record() {
    let src = r#"@book{bad, title="unclosed @book{good, title="kept"}"#;
    let report = recover(src);
    assert_eq!(report.issues.len(), 1);
    assert_eq!(report.entries.len(), 1);
    assert_eq!(report.entries[0].citation_key, "good");
  }

  #[test]
  fn keeps_thousands_of_records_on_both_sides_of_one_error() {
    let mut src = String::new();
    for i in 0..10_000 {
      if i == 5000 {
        src.push_str("@article{broken, title={unclosed\n");
      }
      src.push_str(&format!("@misc{{ref{i}, year=2026}}\n"));
    }
    let report = recover(&src);
    assert_eq!(report.entries.len(), 10_000);
    assert_eq!(report.entries[9999].citation_key, "ref9999");
    assert_eq!(report.issues.len(), 1);
    assert_eq!(report.issues[0].line, 5001);
  }
}
