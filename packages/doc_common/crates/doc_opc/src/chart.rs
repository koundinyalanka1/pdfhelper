//! Read the data saved in a DrawingML chart. Never follow an external
//! workbook link. Keep the original chart part intact for round trips.
use super::{rel, Package, Rels};
use doc_xml::{ns, Element};

pub const POINTS: usize = 512;
const SERIES: usize = 12;

#[derive(Clone, Debug, PartialEq)]
pub struct Chart {
    pub kind: &'static str,
    pub title: String,
    pub grouping: String,
    pub labels: Vec<String>,
    pub categories: Option<String>,
    pub series: Vec<Series>,
    pub truncated: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Series {
    pub name: String,
    pub color: Option<u32>,
    pub values: Vec<Option<f64>>,
    pub reference: Option<String>,
    pub x: Vec<Option<f64>>,
    pub x_reference: Option<String>,
}

fn child<'a>(e: &'a Element, name: &str) -> Option<&'a Element> {
    e.elements().find(|v| v.local() == name)
}

fn val<'a>(e: &'a Element, name: &str) -> Option<&'a str> {
    child(e, name)?.attr(ns::NONE, "val")
}

fn text(e: &Element) -> String {
    e.text().chars().take(96).collect()
}

fn reference(e: &Element) -> Option<String> {
    let f = e.descendants().find(|x| x.local() == "f")?.text();
    (!f.is_empty() && f.len() <= 1024).then_some(f)
}

fn points<T: Default>(e: &Element, truncated: &mut bool, parse: impl Fn(&Element) -> T) -> Vec<T> {
    let mut out = Vec::new();
    for pt in e.descendants().filter(|x| x.local() == "pt") {
        let Some(idx) = pt
            .attr(ns::NONE, "idx")
            .and_then(|s| s.parse::<usize>().ok())
        else {
            continue;
        };
        if idx >= POINTS {
            *truncated = true;
            continue;
        }
        if let Some(v) = child(pt, "v") {
            if idx >= out.len() {
                out.resize_with(idx + 1, T::default);
            }
            out[idx] = parse(v);
        }
    }
    out
}

fn numeric(e: &Element) -> Option<f64> {
    e.text()
        .trim()
        .parse::<f64>()
        .ok()
        .filter(|n| n.is_finite())
}

impl Chart {
    pub fn read(pkg: &Package, rels: &Rels, id: &str) -> Option<Self> {
        let r = rels.by_id(id)?;
        if !rel::is(&r.rel_type, rel::CHART) {
            return None;
        }
        let doc = pkg.read_xml(&rels.part_of(&r)?).ok()?;
        Self::parse(&doc.root)
    }

    fn parse(root: &Element) -> Option<Self> {
        let chart = child(root, "chart")?;
        let area = child(chart, "plotArea")?;
        let mut plots = area.elements().filter(|e| e.local().ends_with("Chart"));
        let plot = plots.next()?;
        // Mixed axes/combination plots must not be drawn as one series.
        if plots.next().is_some() {
            return None;
        }
        let kind = match plot.local() {
            "barChart" | "bar3DChart" if val(plot, "barDir") == Some("bar") => "bar",
            "barChart" | "bar3DChart" => "column",
            "lineChart" | "line3DChart" => "line",
            "areaChart" | "area3DChart" => "area",
            "pieChart" | "pie3DChart" => "pie",
            "doughnutChart" => "doughnut",
            "scatterChart" => "scatter",
            _ => return None,
        };
        let mut title = String::new();
        if let Some(tx) = child(chart, "title").and_then(|t| child(t, "tx")) {
            for v in tx
                .descendants()
                .filter(|e| matches!(e.local(), "t" | "v"))
                .take(16)
            {
                title.push_str(&text(v));
            }
        }
        let mut result = Chart {
            kind,
            title: title.chars().take(128).collect(),
            grouping: val(plot, "grouping")
                .unwrap_or_default()
                .chars()
                .take(20)
                .collect(),
            labels: Vec::new(),
            categories: None,
            series: Vec::new(),
            truncated: false,
        };
        for ser in plot.elements().filter(|e| e.local() == "ser") {
            if result.series.len() == SERIES {
                result.truncated = true;
                break;
            }
            let data = child(ser, if kind == "scatter" { "yVal" } else { "val" })?;
            if let Some(cat) = child(ser, "cat").filter(|_| result.series.is_empty()) {
                result.labels = points(cat, &mut result.truncated, text);
                result.categories = reference(cat);
            }
            let name = child(ser, "tx")
                .and_then(|tx| tx.descendants().find(|v| v.local() == "v"))
                .map(text)
                .unwrap_or_default();
            let color = child(ser, "spPr")
                .and_then(|s| s.descendants().find(|e| e.local() == "srgbClr"))
                .and_then(|c| c.attr(ns::NONE, "val"))
                .filter(|s| s.len() == 6)
                .and_then(|s| u32::from_str_radix(s, 16).ok());
            let x = child(ser, "xVal");
            result.series.push(Series {
                name,
                color,
                values: points(data, &mut result.truncated, numeric),
                reference: reference(data),
                x: x.map(|x| points(x, &mut result.truncated, numeric))
                    .unwrap_or_default(),
                x_reference: x.and_then(reference),
            });
        }
        (!result.series.is_empty()).then_some(result)
    }

    pub fn has_values(&self) -> bool {
        self.series.iter().any(|s| {
            s.values.iter().enumerate().any(|(i, v)| {
                v.is_some() && (self.kind != "scatter" || s.x.get(i).is_some_and(Option::is_some))
            })
        })
    }
}

/// Resolve the actual drawing frames, in document order. Ignore unused,
/// linked or malformed parts without interrupting workbook import.
pub fn on_sheet(pkg: &Package, part: &str, limit: usize) -> Vec<Chart> {
    let mut charts = Vec::new();
    if limit == 0 {
        return charts;
    }
    let Ok(rels) = pkg.rels(part) else {
        return charts;
    };
    for drawing in rels.of_kind("drawing").into_iter().take(4) {
        let Some(path) = rels.part_of(&drawing) else {
            continue;
        };
        let (Ok(doc), Ok(links)) = (pkg.read_xml(&path), pkg.rels(&path)) else {
            continue;
        };
        for frame in doc
            .root
            .descendants()
            .filter(|e| e.local() == "chart")
            .take(limit)
        {
            if let Some(chart) = frame
                .attr(ns::R, "id")
                .and_then(|id| Chart::read(pkg, &links, id))
            {
                charts.push(chart);
                if charts.len() == limit {
                    return charts;
                }
            }
        }
    }
    charts
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn read_sparse_cached_series_and_reject_external_targets() {
        let mut pkg = Package::empty();
        let mut links = Rels::empty("xl/drawings/drawing1.xml");
        let id = links.add(&rel::uri(rel::CHART), "xl/charts/chart1.xml");
        let ext = links.add_external(&rel::uri(rel::CHART), "https://example.invalid/chart.xml");
        assert!(Chart::read(&pkg, &links, &ext).is_none());
        pkg.set(
            "xl/charts/chart1.xml",
            br#"<chartSpace><chart>
        <title><tx><rich><p><r><t>Sales</t></r></p></rich></tx></title>
        <plotArea><barChart><barDir val="bar"/><ser><tx><v>April</v></tx>
        <val><numRef><f>Sheet1!$A$1:$A$4</f><numCache>
        <pt idx="3"><v>-2</v></pt><pt idx="2"><v>NaN</v></pt>
        <pt idx="0"><v>11</v></pt><pt idx="999999999"><v>9</v></pt>
        </numCache></numRef></val></ser></barChart></plotArea></chart></chartSpace>"#
                .to_vec(),
        );
        let c = Chart::read(&pkg, &links, &id).unwrap();
        assert_eq!((c.kind, c.title.as_str()), ("bar", "Sales"));
        assert_eq!(c.series[0].values, [Some(11.), None, None, Some(-2.)]);
        assert!(c.truncated);
    }
}
