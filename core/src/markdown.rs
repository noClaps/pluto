//! GitHub's Markdown as HTML for the preview.

use comrak::nodes::{Node, NodeValue};
use comrak::{Arena, Options, format_html, parse_document};
use serde::Serialize;

#[derive(Serialize)]
pub struct Code {
    pub language: String,
    pub text: String,
}
/// The text under an image that stands alone in the paragraph at `position`.
#[derive(Serialize)]
pub struct Caption {
    pub position: String,
    pub html: String,
}
#[derive(Serialize)]
pub struct Math {
    pub tex: String,
    pub display: bool,
}
#[derive(Serialize)]
pub struct Page {
    pub html: String,
    pub code: Vec<Code>,
    pub captions: Vec<Caption>,
    pub math: Vec<Math>,
}

fn options() -> Options<'static> {
    let mut o = Options::default();
    let e = &mut o.extension;
    (
        e.strikethrough,
        e.table,
        e.autolink,
        e.tasklist,
        e.footnotes,
        e.alerts,
        e.math_dollars,
        e.math_code,
    ) = (true, true, true, true, true, true, true, true);
    e.header_id_prefix = Some(String::new());
    e.front_matter_delimiter = Some("---".into());
    // The page removes what GitHub would.
    o.render.r#unsafe = true;
    o.render.sourcepos = true;
    o.render.tasklist_classes = true;
    o
}

fn html(node: Node<'_>, options: &Options) -> String {
    let mut out = String::new();
    let _ = format_html(node, options, &mut out);
    out
}

/// The image of a paragraph that holds nothing else. It may be a link.
fn lone_image<'a>(paragraph: Node<'a>) -> Option<Node<'a>> {
    let mut only = None;
    for child in paragraph.children() {
        match &child.data().value {
            NodeValue::SoftBreak | NodeValue::LineBreak => continue,
            NodeValue::Text(t) if t.trim().is_empty() => continue,
            NodeValue::Image(_) | NodeValue::Link(_) if only.is_none() => only = Some(child),
            _ => return None,
        }
    }
    let only = only?;
    let link = matches!(only.data().value, NodeValue::Link(_));
    if link { lone_image(only) } else { Some(only) }
}

pub fn render(text: &str) -> Page {
    let (arena, options) = (Arena::new(), options());
    let root = parse_document(&arena, text, &options);
    let mut plain = options.clone();
    plain.render.sourcepos = false;
    let (mut code, mut captions, mut math) = (vec![], vec![], vec![]);
    for node in root.descendants() {
        let data = node.data();
        match &data.value {
            NodeValue::Math(m) => math.push(Math {
                tex: m.literal.clone(),
                display: m.display_math,
            }),
            NodeValue::CodeBlock(b) if b.info == "math" => math.push(Math {
                tex: b.literal.clone(),
                display: true,
            }),
            NodeValue::CodeBlock(b) if !b.info.is_empty() => code.push(Code {
                language: b.info.split([' ', ',', '{']).next().unwrap_or("").into(),
                text: b.literal.clone(),
            }),
            NodeValue::Paragraph => {
                if let Some(image) = lone_image(node) {
                    let html: String = image.children().map(|c| html(c, &plain)).collect();
                    if !html.trim().is_empty() {
                        captions.push(Caption {
                            position: data.sourcepos.to_string(),
                            html,
                        })
                    }
                }
            }
            _ => {}
        }
    }
    Page {
        html: html(root, &options),
        code,
        captions,
        math,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn github_markdown() {
        let p = render(
            "---\ntitle: x\n---\n# Hi there\n\n- [x] done\n\n| a | b |\n|---|--:|\n| 1 | 2 |\n\n> [!NOTE]\n> careful\n\nMath $x^2$ and $5 or $6.[^1]\n\n```rust,ignore\nfn a() {}\n```\n\n[^1]: Note\n",
        );
        for want in [
            "data-sourcepos=\"4:1-4:10\"",
            "id=\"hi-there\"",
            "checkbox",
            "<table",
            "markdown-alert-note",
            "data-math-style=\"inline\"",
            "footnote",
        ] {
            assert!(p.html.contains(want), "{want} in {}", p.html)
        }
        assert!(!p.html.contains("title: x"));
        assert!(p.html.contains("$5 or $6"));
        assert_eq!(
            (p.code[0].language.as_str(), p.code[0].text.as_str()),
            ("rust", "fn a() {}\n")
        );
    }
    #[test]
    fn captions() {
        let p =
            render("![A **bold** `x`](a.png)\n\ntext ![no](b.png)\n\n![](c.png)\n\n[![linked](d.png)](https://x.y)\n");
        assert_eq!(
            p.captions.iter().map(|c| c.html.as_str()).collect::<Vec<_>>(),
            ["A <strong>bold</strong> <code>x</code>", "linked"]
        );
        assert!(
            p.html
                .contains(&format!("<p data-sourcepos=\"{}\"", p.captions[0].position))
        );
    }
}
