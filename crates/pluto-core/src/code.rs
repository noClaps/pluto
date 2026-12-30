//! Searching by meaning: names (Symbol) and shapes of code (Pattern).

use std::{borrow::Cow, ffi::c_void, path::Path, sync::RwLock};

use ast_grep_core::{
    Language as _, Pattern, PatternError,
    matcher::PatternBuilder,
    tree_sitter::{LanguageExt, StrDoc},
};
use grep_matcher::Matcher as _;
use grep_regex::RegexMatcher;
use tree_sitter::{Language, Node, Parser};

use crate::search::{Match, Request};

#[derive(Clone)]
pub struct Lang {
    id: String,
    names: Vec<String>,
    grammar: Language,
}

static LANGUAGES: RwLock<Vec<Lang>> = RwLock::new(Vec::new());

/// `names` are file extensions, whole file names, and interpreters after `#!`, separated by commas.
///
/// # Safety
/// `grammar` must be a `TSLanguage` that is never freed.
pub unsafe fn add(id: &str, names: &str, grammar: *const c_void) {
    let grammar = unsafe { Language::from_raw(grammar.cast()) };
    let mut all = LANGUAGES.write().unwrap();
    all.retain(|l| l.id != id);
    all.push(Lang {
        id: id.into(),
        names: names.split(',').map(Into::into).collect(),
        grammar,
    });
}
pub fn named(id: &str) -> Option<Lang> {
    LANGUAGES.read().unwrap().iter().find(|l| l.id == id).cloned()
}
/// Whether a path ends with names like `.git/config` or `tsconfig.*.json`. Plain names are looked up faster.
fn fits(pattern: &str, path: &Path) -> bool {
    if pattern.starts_with("#!") || !pattern.contains(['*', '/']) {
        return false;
    }
    let mut parts = path.iter().rev().map(|p| p.to_str().unwrap_or(""));
    pattern.rsplit('/').all(|want| {
        parts.next().is_some_and(|part| match want.split_once('*') {
            Some((a, b)) => part.len() >= a.len() + b.len() && part.starts_with(a) && part.ends_with(b),
            None => part == want,
        })
    })
}
pub fn of(path: &Path) -> Option<Lang> {
    let (name, ext) = (
        path.file_name()?.to_str()?,
        path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase(),
    );
    let all = LANGUAGES.read().unwrap();
    all.iter()
        .find(|l| l.names.iter().any(|n| n == name))
        .or_else(|| all.iter().find(|l| l.names.iter().any(|n| fits(n, path))))
        .or_else(|| all.iter().find(|l| !ext.is_empty() && l.names.contains(&ext)))
        .cloned()
}
/// The program that a first line like `#!/usr/bin/env python3` names, without its folder and version.
pub fn interpreter(text: &str) -> Option<&str> {
    let line = text.strip_prefix("#!")?.lines().next()?;
    let mut words = line.split_whitespace();
    let mut program = words.next()?.rsplit('/').next()?;
    if program == "env" {
        // Its options, and variables it sets, come first.
        program = words
            .find(|w| !w.starts_with('-') && !w.contains('='))?
            .rsplit('/')
            .next()?;
    }
    let program = program.trim_end_matches(|c: char| c.is_ascii_digit() || c == '.');
    (!program.is_empty()).then_some(program)
}
/// The language of a file whose name does not say it.
pub fn by_interpreter(path: &Path) -> Option<Lang> {
    use std::io::Read;
    let mut start = Vec::new();
    std::fs::File::open(path).ok()?.take(256).read_to_end(&mut start).ok()?;
    let name = format!("#!{}", interpreter(&String::from_utf8_lossy(&start))?);
    let all = LANGUAGES.read().unwrap();
    all.iter().find(|l| l.names.contains(&name)).cloned()
}

impl ast_grep_core::Language for Lang {
    /// A letter each grammar accepts in names, standing in for `$`.
    fn expando_char(&self) -> char {
        match self.id.as_str() {
            "rust" | "go" | "swift" => 'µ',
            "c" => '𐀀',
            "css" | "scss" | "sql" | "make" => '_',
            "html" => 'z',
            _ => '$',
        }
    }
    fn pre_process_pattern<'q>(&self, query: &'q str) -> Cow<'q, str> {
        let stand_in = self.expando_char();
        if stand_in == '$' {
            return Cow::Borrowed(query);
        }
        let (mut out, mut dollars) = (String::new(), 0);
        for c in query.chars().map(Some).chain([None]) {
            if c == Some('$') {
                dollars += 1;
                continue;
            }
            let special = dollars == 3 || c.is_some_and(|c| c.is_ascii_uppercase() || c == '_');
            out.extend(std::iter::repeat_n(if special { stand_in } else { '$' }, dollars));
            dollars = 0;
            out.extend(c);
        }
        Cow::Owned(out)
    }
    fn kind_to_id(&self, kind: &str) -> u16 {
        self.grammar.id_for_node_kind(kind, true)
    }
    fn field_to_id(&self, field: &str) -> Option<u16> {
        self.grammar.field_id_for_name(field).map(|f| f.get())
    }
    fn build_pattern(&self, builder: &PatternBuilder) -> Result<Pattern, PatternError> {
        builder.build(|src| StrDoc::try_new(src, self.clone()))
    }
}
impl LanguageExt for Lang {
    fn get_ts_language(&self) -> Language {
        self.grammar.clone()
    }
}

/// Reads a pattern as this language would inside a function, where that differs from the top of a file.
fn pattern(source: &str, lang: &Lang) -> Option<Pattern> {
    let source = source.trim();
    let around = match lang.id.as_str() {
        "go" => ("package p\nfunc _() { ", " }"),
        "c" => ("void _() { ", "; }"),
        "css" | "scss" => ("a { ", " }"),
        "rust" => ("fn _() { ", " }"),
        "sql" => ("select ", ";"),
        _ => ("", ""),
    };
    let inside = || {
        if around.0.is_empty() {
            return None;
        }
        let text = lang.pre_process_pattern(source);
        let whole = format!("{}{text}{}", around.0, around.1);
        let mut parser = Parser::new();
        parser.set_language(&lang.grammar).ok()?;
        let tree = parser.parse(&whole, None)?;
        if tree.root_node().has_error() {
            return None;
        }
        let (a, b) = (around.0.len(), around.0.len() + text.len());
        let node = tree.root_node().named_descendant_for_byte_range(a, b)?;
        // Lone names would find the wrapper's own name first.
        if node.byte_range() != (a..b) || node.named_child_count() == 0 {
            return None;
        }
        Pattern::contextual(&format!("{}{source}{}", around.0, around.1), node.kind(), lang.clone()).ok()
    };
    let plain = || Pattern::try_new(source, lang.clone()).ok().filter(|p| !p.has_error());
    if lang.id == "rust" {
        plain().or_else(inside)
    } else {
        inside().or_else(plain)
    }
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Kind {
    Function,
    Type,
    Variable,
    Other,
}

/// What a name defines, or None where it is only used.
fn defines(name: Node) -> Option<Kind> {
    let (mut child, mut function) = (name, false);
    for _ in 0..16 {
        let parent = child.parent()?;
        let kind = parent.kind();
        let is = |field| {
            parent
                .children_by_field_name(field, &mut parent.walk())
                .any(|n| n == child)
        };
        let wraps = match kind {
            "pattern" => true,
            "expression_list" => parent.parent().is_some_and(|g| {
                matches!(g.kind(), "short_var_declaration" | "range_clause")
                    && g.child_by_field_name("left") == Some(parent)
            }),
            "parenthesized_declarator" => true,
            "variable_declarator" | "match_pattern" => false,
            k if k.ends_with("_declarator") => is("declarator"),
            k if k.ends_with("_pattern") => !is("type") && !is("key") && !is("right"),
            _ => false,
        };
        if wraps {
            function |= kind == "function_declarator";
            child = parent;
            continue;
        }
        let named = is("name")
            || is("pattern")
            || is("declarator")
            || is("left")
            || is("parameter")
            || matches!(kind, "formal_parameters" | "closure_parameters" | "lambda_parameter");
        if !named {
            return None;
        }
        let has = |parts: &[&str]| parts.iter().any(|p| kind.contains(p));
        return Some(match kind {
            "variable_declarator" => match parent.child_by_field_name("value").map(|v| v.kind()) {
                Some("arrow_function" | "function_expression" | "generator_function") => Kind::Function,
                _ => Kind::Variable,
            },
            "arrow_function"
            | "short_var_declaration"
            | "range_clause"
            | "let_condition"
            | "for_expression"
            | "for_in_statement"
            | "for_statement"
            | "catch_clause"
            | "preproc_def"
            | "formal_parameters"
            | "closure_parameters"
            | "lambda_parameter" => Kind::Variable,
            "declaration" | "field_declaration" => {
                if function {
                    Kind::Function
                } else {
                    Kind::Variable
                }
            }
            "type_definition" => Kind::Type,
            // `Foo { x: 1 }` names a type without defining it.
            k if k.ends_with("_expression") && !matches!(k, "function_expression" | "class_expression") => return None,
            "mod_item" | "internal_module" | "module" | "package_clause" => Kind::Other,
            "struct_specifier" | "enum_specifier" | "union_specifier"
                if parent.child_by_field_name("body").is_none() =>
            {
                return None;
            }
            _ if has(&[
                "enum_variant",
                "enum_entry",
                "enumerator",
                "parameter_declaration",
                "const_item",
                "static_item",
                "field_def",
                "property",
                "let_declaration",
                "var_spec",
                "const_spec",
            ]) =>
            {
                Kind::Variable
            }
            _ if has(&["type_parameter"]) => Kind::Type,
            _ if has(&["parameter"]) => Kind::Variable,
            _ if has(&["function", "method", "macro_def", "macro_rule"]) => Kind::Function,
            _ if has(&[
                "struct",
                "class",
                "enum",
                "union",
                "trait",
                "interface",
                "protocol",
                "type_item",
                "type_spec",
                "type_alias",
                "typealias",
                "associated",
            ]) =>
            {
                Kind::Type
            }
            _ => return None,
        });
    }
    None
}

/// What a name seems to stand for where it is used.
fn used_as(name: Node) -> Kind {
    if name.kind() == "type_identifier" {
        return Kind::Type;
    }
    let mut child = name;
    while let Some(parent) = child.parent() {
        let kind = parent.kind();
        if kind == "macro_invocation" {
            return if parent.child_by_field_name("macro") == Some(child) {
                Kind::Function
            } else {
                Kind::Variable
            };
        }
        if matches!(kind, "call_expression" | "new_expression") {
            return if parent.child(0) == Some(child) || parent.child_by_field_name("function") == Some(child) {
                Kind::Function
            } else {
                Kind::Variable
            };
        }
        // `a.b.name(…)`: only the last name is called.
        if child.end_byte() != parent.end_byte() || parent.end_byte() != name.end_byte() {
            break;
        }
        child = parent;
    }
    Kind::Variable
}

/// Finds one query in files of any known language.
pub struct Finder<'a> {
    request: &'a Request,
    literal: &'a RegexMatcher,
    /// Patterns are built once per language.
    patterns: Vec<(String, Pattern)>,
}
impl<'a> Finder<'a> {
    pub fn new(request: &'a Request, literal: &'a RegexMatcher, only: Option<&Lang>) -> Result<Self, String> {
        let mut patterns = vec![];
        if request.mode == "pattern" {
            let all = match only {
                Some(l) => vec![l.clone()],
                None => LANGUAGES.read().unwrap().clone(),
            };
            patterns = all
                .iter()
                .filter_map(|l| Some((l.id.clone(), pattern(&request.query, l)?)))
                .collect();
            if patterns.is_empty() {
                return Err("Not a valid pattern".into());
            }
        }
        Ok(Self {
            request,
            literal,
            patterns,
        })
    }
    pub fn find(&self, text: &str, lang: &Lang) -> Vec<Match> {
        let found = if self.request.mode == "pattern" {
            self.shapes(text, lang)
        } else {
            self.names(text, lang)
        };
        let mut places = Places {
            text,
            line: 0,
            column: 0,
            seen: 0,
        };
        found
            .into_iter()
            .map(|(range, replacement)| {
                let (line, start) = places.at(range.start);
                let (end_line, end) = places.clone().at(range.end);
                Match {
                    line,
                    start,
                    end,
                    end_line: (end_line != line).then_some(end_line),
                    replacement,
                }
            })
            .collect()
    }
    fn shapes(&self, text: &str, lang: &Lang) -> Vec<(std::ops::Range<usize>, Option<String>)> {
        let Some((_, pattern)) = self.patterns.iter().find(|(id, _)| *id == lang.id) else {
            return vec![];
        };
        if !text.contains(&*pattern.fixed_string()) {
            return vec![];
        }
        let Ok(doc) = StrDoc::try_new(text, lang.clone()) else {
            return vec![];
        };
        let root = ast_grep_core::AstGrep::doc(doc);
        let (mut out, mut last) = (vec![], 0);
        for m in root.root().find_all(pattern) {
            let range = m.range();
            // A match inside another one is part of it.
            if range.start < last || range.is_empty() {
                continue;
            }
            last = range.end;
            let replacement = self
                .request
                .replacement
                .as_deref()
                .map(|r| String::from_utf8_lossy(&m.replace_by(r).inserted_text).into_owned());
            out.push((range, replacement));
        }
        out
    }
    fn names(&self, text: &str, lang: &Lang) -> Vec<(std::ops::Range<usize>, Option<String>)> {
        if !self.literal.is_match(text.as_bytes()).unwrap_or(false) {
            return vec![];
        }
        let mut parser = Parser::new();
        if parser.set_language(&lang.grammar).is_err() {
            return vec![];
        }
        let Some(tree) = parser.parse(text, None) else {
            return vec![];
        };
        let mut out = vec![];
        let _ = self.literal.find_iter(text.as_bytes(), |m| {
            let Some(node) = tree.root_node().named_descendant_for_byte_range(m.start(), m.end()) else {
                return true;
            };
            let kind = node.kind();
            if node.named_child_count() > 0
                || !(kind.contains("identifier") || matches!(kind, "class_name" | "id_name" | "word" | "name"))
            {
                return true;
            }
            let (defined, wanted) = (defines(node), self.request.scope.as_str());
            if (wanted == "definitions" && defined.is_none()) || (wanted == "uses" && defined.is_some()) {
                return true;
            }
            let kind = defined.unwrap_or_else(|| used_as(node));
            let fits = match self.request.kind.as_str() {
                "function" => kind == Kind::Function,
                "type" => kind == Kind::Type,
                "variable" => kind == Kind::Variable,
                _ => true,
            };
            // With Whole Words the query is the entire name.
            if fits && (!self.request.word || node.byte_range() == (m.start()..m.end())) {
                out.push((m.start()..m.end(), None))
            }
            true
        });
        out
    }
}

/// Turns byte offsets, in ascending order, into lines and UTF-16 columns.
#[derive(Clone)]
struct Places<'a> {
    text: &'a str,
    line: u64,
    column: usize,
    /// How far these were counted.
    seen: usize,
}
impl Places<'_> {
    fn at(&mut self, offset: usize) -> (u64, usize) {
        let mut passed = &self.text[self.seen..offset];
        if let Some(i) = passed.rfind('\n') {
            self.line += passed.bytes().filter(|b| *b == b'\n').count() as u64;
            self.column = 0;
            passed = &passed[i + 1..];
        }
        self.column += passed.encode_utf16().count();
        self.seen = offset;
        (self.line, self.column)
    }
}

#[cfg(test)]
mod tests {
    use super::{Places, fits, interpreter};
    use std::path::Path;
    #[test]
    fn names_with_folders() {
        for (pattern, path, is) in [
            (".git/config", "/a/.git/config", true),
            (".git/config", "/a/config", false),
            (".git/config", "/a/b.git/config", false),
            ("tsconfig.*.json", "/a/tsconfig.app.json", true),
            ("tsconfig.*.json", "/a/tsconfig.json", false),
            (".vscode/*.json", "/a/.vscode/b.json", true),
            (".vscode/*.json", "/a/.vscode/b/c.json", false),
            // Plain names are compared elsewhere.
            ("Makefile", "/a/Makefile", false),
            ("#!a/b*", "/#!a/b*", false),
        ] {
            assert_eq!(fits(pattern, Path::new(path)), is, "{pattern} {path}");
        }
    }
    #[test]
    fn places() {
        let text = "aé𝄞b\n\nça va\r\nx";
        let mut p = Places {
            text,
            line: 0,
            column: 0,
            seen: 0,
        };
        let found: Vec<_> = text.char_indices().map(|(i, _)| p.at(i)).collect();
        let slow = |i: usize| {
            let start = text[..i].rfind('\n').map_or(0, |n| n + 1);
            (text[..i].matches('\n').count() as u64, text[start..i].encode_utf16().count())
        };
        assert_eq!(found, text.char_indices().map(|(i, _)| slow(i)).collect::<Vec<_>>());
        assert_eq!(p.at(text.len()), slow(text.len()));
    }
    #[test]
    fn interpreters() {
        for (line, name) in [
            ("#!/bin/bash\necho", Some("bash")),
            ("#! /bin/sh -e\r\n", Some("sh")),
            ("#!/usr/bin/env python3.12", Some("python")),
            ("#!/usr/bin/env -S -i A=b uv run --script\n", Some("uv")),
            ("#!/usr/bin/env\nbash", None),
            ("#!\n/bin/bash", None),
            ("\n#!/bin/bash", None),
            ("#!/opt/7", None),
            ("# a", None),
        ] {
            assert_eq!(interpreter(line), name, "{line}");
        }
    }
}
