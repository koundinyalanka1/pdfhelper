//! Read the data saved in a DrawingML chart. Never follow an external
//! workbook link. Keep the original chart part intact for round trips.
mod edit;
use super::{rel, Package, Rels};
use doc_xml::{ns, Element};
pub use edit::edit_chart;

pub const POINTS: usize = 512;
const SERIES: usize = 12;

#[derive(Clone, Debug, PartialEq)]
pub struct Chart {
    pub part: String,
    pub editable_title: bool,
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
    pub kind: &'static str,
    pub secondary: bool,
    pub name: String,
    pub editable_name: bool,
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

fn plot_kind(plot: &Element) -> Option<&'static str> {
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
    Some(kind)
}

impl Chart {
    pub fn part(rels: &Rels, id: &str) -> Option<String> {
        let r = rels.by_id(id)?;
        if !rel::is(&r.rel_type, rel::CHART) {
            return None;
        }
        rels.part_of(&r)
    }

    pub fn read(pkg: &Package, rels: &Rels, id: &str) -> Option<Self> {
        let part = Self::part(rels, id)?;
        let doc = pkg.read_xml(&part).ok()?;
        Self::parse(&doc.root, &part)
    }

    pub fn parse(root: &Element, part: &str) -> Option<Self> {
        if root.local() != "chartSpace" {
            return None;
        }
        let chart = child(root, "chart")?;
        let area = child(chart, "plotArea")?;
        let plots: Vec<_> = area
            .elements()
            .filter(|e| e.local().ends_with("Chart"))
            .take(5)
            .collect();
        let plot = *plots.first()?;
        if plots.len() > 4 {
            return None;
        }
        let combo = plots.len() > 1;
        let kind = if combo { "combo" } else { plot_kind(plot)? };
        let mut value_axes = Vec::new();
        let mut category_axes = Vec::new();
        for axis in area.elements() {
            if let Some(id) = val(axis, "axId") {
                match axis.local() {
                    "valAx" => value_axes.push((id, val(axis, "axPos"))),
                    "catAx" | "dateAx" => category_axes.push(id),
                    _ => {}
                }
            }
        }
        let mut title = String::new();
        if let Some(tx) = child(chart, "title").and_then(|t| child(t, "tx")) {
            for v in tx.descendants().filter(|e| matches!(e.local(), "t" | "v")) {
                title.extend(v.text().chars().take(129));
                if title.chars().count() > 128 {
                    break;
                }
            }
        }
        let mut result = Chart {
            part: part.to_owned(),
            editable_title: edit::can_edit_title(chart) && title.chars().count() <= 128,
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
        let mut first_axis = None;
        let mut second_axis = None;
        for plot in plots {
            let kind = plot_kind(plot)?;
            let mut secondary = false;
            if combo {
                // Scatter and horizontal axes cannot share the category geometry.
                if !matches!(kind, "column" | "area" | "line")
                    || matches!(val(plot, "grouping"), Some("stacked" | "percentStacked"))
                {
                    return None;
                }
                let axes = plot
                    .elements()
                    .filter(|e| e.local() == "axId")
                    .filter_map(|e| e.attr(ns::NONE, "val"));
                let axis = axes.filter(|id| !category_axes.contains(id)).last();
                if let Some(id) = axis {
                    // Some producers give both axes the same position.
                    // Never merge two distinct value scales in that case.
                    let (first, right) = *first_axis.get_or_insert_with(|| {
                        let pos = value_axes.iter().find(|(key, _)| *key == id);
                        (id, pos.is_some_and(|(_, side)| *side == Some("r")))
                    });
                    if first != id && *second_axis.get_or_insert(id) != id {
                        return None;
                    }
                    secondary = if first == id { right } else { !right };
                }
            }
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
                    .and_then(|s| {
                        if kind == "line" {
                            child(s, "ln")
                        } else {
                            Some(s)
                        }
                    })
                    .and_then(|s| child(s, "solidFill"))
                    .and_then(|s| child(s, "srgbClr"))
                    .and_then(|c| c.attr(ns::NONE, "val"))
                    .filter(|s| s.len() == 6)
                    .and_then(|s| u32::from_str_radix(s, 16).ok());
                let x = child(ser, "xVal");
                result.series.push(Series {
                    kind,
                    secondary,
                    editable_name: edit::can_edit_name(ser),
                    name,
                    color,
                    values: points(data, &mut result.truncated, numeric),
                    reference: reference(data),
                    x: x.map(|x| points(x, &mut result.truncated, numeric))
                        .unwrap_or_default(),
                    x_reference: x.and_then(reference),
                });
            }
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

#[cfg(test)]
mod edit_tests {
    use super::*;
    use doc_xml::Document;
    #[test]
    fn mixed_plot_keeps_secondary_axis_and_unrelated_xml() {
        let mut d = Document::parse_str(r#"<c:chartSpace xmlns:c="http://schemas.openxmlformats.org/drawingml/2006/chart"><c:chart>
        <c:plotArea><c:barChart><c:barDir val="col"/><c:ser><c:val><c:numLit><c:pt idx="0"><c:v>52</c:v></c:pt></c:numLit></c:val></c:ser><c:axId val="1"/><c:axId val="2"/></c:barChart>
        <c:lineChart><c:ser><c:val><c:numRef><c:f>Rates!$A$1</c:f><c:numCache><c:pt idx="0"><c:v>0.23</c:v></c:pt></c:numCache></c:numRef></c:val></c:ser><c:axId val="1"/><c:axId val="3"/></c:lineChart>
        <c:valAx><c:axId val="2"/><c:axPos val="l"/></c:valAx><c:valAx><c:axId val="3"/><c:axPos val="r"/></c:valAx>
        </c:plotArea><c:extLst><c:ext uri="keep"/></c:extLst></c:chart></c:chartSpace>"#).unwrap();
        edit_chart(
            &mut d,
            "chart.xml",
            Some("Plan & actual"),
            &[(0, 0x112233), (1, 0xff3344)],
            &[(1, "Growth & costs".into())],
        )
        .unwrap();
        let mut again = Document::parse(&d.to_bytes()).unwrap();
        let c = Chart::parse(&again.root, "chart.xml").unwrap();
        assert_eq!(c.kind, "combo");
        assert_eq!(c.title, "Plan & actual");
        assert_eq!(c.series[0].kind, "column");
        assert_eq!(c.series[0].color, Some(0x112233));
        assert!(c.series[1].secondary && !c.series[0].secondary);
        assert_eq!(c.series[1].reference.as_deref(), Some("Rates!$A$1"));
        assert_eq!(c.series[1].color, Some(0xff3344));
        assert_eq!(c.series[1].name, "Growth & costs");
        assert!(again.root.to_xml().contains("uri=\"keep\""));
        assert_eq!(
            edit_chart(&mut again, "chart.xml", Some("New"), &[], &[])
                .unwrap()
                .title,
            "New"
        );
    }

    #[test]
    fn long_titles_and_axes_with_matching_positions() {
        let mut d = Document::parse_str(
            r#"<chartSpace><chart><plotArea>
        <lineChart><ser><val/></ser><axId val="2"/></lineChart>
        <areaChart><ser><val/></ser><axId val="3"/></areaChart>
        <valAx><axId val="2"/><axPos val="l"/></valAx>
        <valAx><axId val="3"/><axPos val="l"/></valAx>
        </plotArea></chart></chartSpace>"#,
        )
        .unwrap();
        let text = "月".repeat(128);
        let c = edit_chart(&mut d, "c", Some(&text), &[], &[]).unwrap();
        assert_eq!(c.title, text);
        assert!(!c.series[0].secondary && c.series[1].secondary);
        let xml = d.root.to_xml().replace(&text, &"月".repeat(129));
        let mut too_long = Document::parse_str(&xml).unwrap();
        assert!(edit_chart(&mut too_long, "c", Some("overwrite"), &[], &[]).is_err());
    }

    #[test]
    fn linked_series_cannot_be_replaced_with_literal_text() {
        let mut d = Document::parse_str(r#"<chartSpace><chart><plotArea><lineChart>
        <ser><tx><strRef><f>Sheet1!A1</f><strCache><pt idx="0"><v>Actual</v></pt></strCache></strRef></tx><val/></ser>
        <ser><tx><v>Plan</v></tx><val/></ser></lineChart></plotArea></chart></chartSpace>"#).unwrap();
        let c = Chart::parse(&d.root, "c").unwrap();
        assert!(!c.series[0].editable_name && c.series[1].editable_name);
        let before = d.to_bytes();
        assert!(edit_chart(&mut d, "c", None, &[], &[(0, "Other".into())]).is_err());
        assert_eq!(before, d.to_bytes());
        let changed = edit_chart(&mut d, "c", None, &[], &[(1, "Expected".into())]).unwrap();
        assert_eq!(changed.series[1].name, "Expected");
        assert!(d.root.to_xml().contains("Sheet1!A1"));
    }

    #[test]
    fn linked_titles_are_never_flattened() {
        let mut d=Document::parse_str("<chartSpace><chart><title><tx><strRef><f>Sheet1!A1</f></strRef></tx></title><plotArea><lineChart><ser><val/></ser></lineChart></plotArea></chart></chartSpace>").unwrap();
        let original = d.to_bytes();
        assert!(edit_chart(&mut d, "c", Some("Title"), &[], &[]).is_err());
        assert_eq!(original, d.to_bytes());
    }
}
