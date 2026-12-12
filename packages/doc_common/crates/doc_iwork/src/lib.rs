//! Read only the user-facing objects of a packaged iWork document.
//! Keep formulas, external resources, masters and review data out of copies.
use doc_opc::Package;
use doc_xml::{Document, Element};
use std::io::Read;

mod iwa;
mod slides;
mod tables;
pub use slides::{presentation, Frame, Presentation};
pub use tables::{workbook, CellValue, Table};
const MAX_PART: usize = 32 << 20;
const MAX_TEXT: usize = 8 << 20;
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    Invalid,
    Unsupported,
    Limit,
}
type Result<T> = std::result::Result<T, Error>;

pub fn pages_body(bytes: &[u8]) -> Result<String> {
    let mut a = iwa::Archive::default();
    a.add(bytes)?;
    let doc = a.object(1, 10000)?;
    let body = iwa::reference(doc, 4)?;
    iwa::storage(a.object(body, 2001)?)
}

fn attr<'a>(e: &'a Element, name: &str) -> Option<&'a str> {
    e.attrs
        .iter()
        .find(|a| a.local() == name)
        .map(|a| a.value.as_str())
}
fn child<'a>(e: &'a Element, name: &str) -> Option<&'a Element> {
    e.elements().find(|c| c.local() == name)
}
fn index(pkg: &Package, file: &str) -> Result<Option<Document>> {
    let plain = if pkg.exists(file) {
        pkg.read(file).map_err(|_| Error::Invalid)?
    } else if pkg.exists(&format!("{file}.gz")) {
        let b = pkg
            .read(&format!("{file}.gz"))
            .map_err(|_| Error::Invalid)?;
        let mut data = Vec::new();
        flate2::read::GzDecoder::new(b.as_slice())
            .take(MAX_PART as u64 + 1)
            .read_to_end(&mut data)
            .map_err(|_| Error::Invalid)?;
        data
    } else {
        return Ok(None);
    };
    if plain.len() > MAX_PART {
        return Err(Error::Limit);
    }
    Document::parse(&plain)
        .map(Some)
        .map_err(|_| Error::Invalid)
}
fn text(e: &Element) -> Result<String> {
    use doc_xml::Node;
    let mut out = String::new();
    let mut stack = vec![e.children.iter()];
    while let Some(it) = stack.last_mut() {
        match it.next() {
            None => {
                stack.pop();
            }
            Some(Node::Text(t) | Node::CData(t)) => out.push_str(t),
            Some(Node::Element(e)) => match e.local() {
                "br" | "cr" | "line-break" => out.push('\n'),
                "tab" => out.push('\t'),
                "placeholder" | "ghost-text" | "annotation" | "comment" | "deleted-text"
                | "script" => (),
                _ => stack.push(e.children.iter()),
            },
            _ => (),
        }
        if out.len() > MAX_TEXT {
            return Err(Error::Limit);
        }
    }
    Ok(out)
}
