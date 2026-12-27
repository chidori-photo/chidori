// Writes made-up libraries, and beside each what LightCraft itself reads from it. make.sh says how.
// It has to be built in LightCraft's repository, and isn't part of chidori.
use std::path::Path;
use std::sync::Arc;

use lightcraft_catalog::keywords::{KeywordInfo, KeywordNode};
use lightcraft_catalog::*;
use serde_json::{Value, json};

type Any<T> = std::result::Result<T, Box<dyn std::error::Error>>;

fn open(dir: &Path) -> Any<(Journal, Catalog, LoadReport)> {
    std::fs::create_dir_all(dir)?;
    std::fs::File::create(dir.join("catalog.lock"))?;
    Ok(Journal::open(Box::new(FsStore::open(dir)?))?)
}

fn copy(from: &Path, to: &Path) -> Any<()> {
    std::fs::create_dir_all(to)?;
    for e in std::fs::read_dir(from)? {
        let e = e?;
        if e.file_type()?.is_dir() { copy(&e.path(), &to.join(e.file_name()))? } else { std::fs::copy(e.path(), to.join(e.file_name()))?; }
    }
    Ok(())
}

fn tree(nodes: &[KeywordNode], above: &[String], out: &mut Vec<Vec<String>>) {
    for n in nodes {
        let mut path = above.to_vec();
        path.push(n.name.clone());
        out.push(path.clone());
        tree(&n.children, &path, out);
    }
}

/// What LightCraft has in memory after it opened a copy of the library.
fn expected(dir: &Path) -> Any<()> {
    let again = dir.with_extension("again");
    copy(&dir.join("library"), &again)?;
    let (_, c, r) = open(&again)?;
    assert_eq!((r.failed, r.torn_bytes, r.damaged.as_ref(), r.repaired.len()), (0, 0, None, 0));
    let photos: Vec<Value> = c.photos().map(|p| json!({
        "id": p.id.0, "path": match &p.source { Source::File { path } => Some(path), _ => None },
        "fileSize": p.file_size, "width": p.width, "height": p.height, "captured": p.captured,
        "keywords": p.meta.keywords, "rating": p.rating, "label": p.label, "flag": p.flag,
        "deleted": p.deleted, "browsed": p.local, "copyOf": p.copy_of,
    })).collect();
    let mut keywords = Vec::new();
    tree(&c.keyword_tree(), &[], &mut keywords);
    let labels: Vec<(ColorLabel, &str)> = ColorLabel::ALL.into_iter().filter_map(|l| c.custom_label_name(l).map(|n| (l, n))).collect();
    let v = json!({
        "sequence": r.snapshot_seq + r.replayed as u64, "replayed": r.replayed, "stale": r.stale,
        "photos": photos, "albums": c.albums().collect::<Vec<_>>(), "keywords": keywords,
        "synonyms": c.listed_keywords().map(|k| k.info.synonyms.len()).sum::<usize>(),
        "labelNames": labels.iter().map(|(l, n)| (serde_json::to_value(l).unwrap().as_str().unwrap().to_string(), json!(n))).collect::<serde_json::Map<_, _>>(),
    });
    std::fs::write(dir.join("expected.json"), v.to_string() + "\n")?;
    std::fs::remove_dir_all(again)?;
    Ok(())
}

struct Library { j: Journal, c: Catalog }

impl Library {
    /// As the app does it: applied, then written down.
    fn go(&mut self, op: Op) -> Op {
        let inverse = self.c.apply(op.clone()).unwrap_or_else(|e| panic!("{op:?}: {e}"));
        self.j.append(&[op]).unwrap();
        inverse
    }
}

fn photo(id: u64) -> Photo {
    let name = format!("IMG_{id:04}.jpg");
    let mut p = Photo::new(PhotoId(id), Source::File { path: format!("/Volumes/photos/library/{}/{name}", 2000 + id % 20) }, &name, "JPEG", 4032, 3024, "2026-10-10T12:00:00");
    p.file_size = 1_000_000 + id;
    p.captured = Some(format!("2019-07-{:02}T15:21:07", id % 28 + 1));
    p
}

fn meta(keywords: &[&str]) -> Box<Meta> {
    Box::new(Meta { camera: "Made Up 1".into(), keywords: keywords.iter().map(|k| k.to_string()).collect(), ..Default::default() })
}

fn edited(exposure: f32) -> Arc<lightcraft_develop::DevelopSettings> {
    let mut s = lightcraft_develop::DevelopSettings::default();
    s.light.exposure = exposure as _;
    Arc::new(s)
}

/// Several segments, and each kind of change in the log.
fn log_library(dir: &Path) -> Any<()> {
    let (mut j, c, _) = open(&dir.join("library"))?;
    j.policy.segment_photos = 3;
    j.policy.segment_bytes = 0;
    let mut l = Library { j, c };
    for id in 1..=12 {
        let mut p = photo(id);
        if id % 2 == 0 { p.meta = *meta(&["Places|Italy|Rome", "Family"]); }
        if id == 3 { p.flag = Flag::Reject; p.label = Some(ColorLabel::Red); }
        if id == 4 { p.copy_of = Some(PhotoId(2)); p.copy_name = Some("Copy 1".into()); }
        if id == 5 { p.local = true; }
        l.go(Op::AddPhoto { photo: Box::new(p) });
    }
    l.go(Op::AddAlbum { album: Album { folder: true, ..Album::new(AlbumId(1), "Trips") } });
    l.go(Op::AddAlbum { album: Album { parent: Some(AlbumId(1)), photos: vec![PhotoId(1), PhotoId(2)], order: Some(1), ..Album::new(AlbumId(2), "Rome") } });
    let smart = |v: Value| Some(Box::new(serde_json::from_value::<Filter>(v).unwrap()));
    l.go(Op::AddAlbum { album: Album { smart: smart(json!({"ruleSet": {"match": "all", "rules": [{"field": "label", "op": "is", "value": "red"}]}})), ..Album::new(AlbumId(3), "Red") } });
    l.go(Op::SetKeyword { path: "Archive".into(), info: Some(KeywordInfo { include_on_export: false, ..Default::default() }) });
    l.go(Op::SetLabelName { label: ColorLabel::Red, name: Some("To print".into()) });
    l.j.snapshot(&l.c)?;

    let id = PhotoId;
    let ops = vec![
        Op::AddPhoto { photo: Box::new({ let mut p = photo(13); p.meta = *meta(&["Places|France|Paris"]); p.label = Some(ColorLabel::Green); p.flag = Flag::Pick; p }) },
        Op::AddPhoto { photo: Box::new(photo(20)) },
        Op::AddPhoto { photo: Box::new(photo(21)) },
        Op::RemovePhoto { id: id(21) },
        Op::SetRating { id: id(1), rating: 4 },
        Op::SetFlag { id: id(1), flag: Flag::Reject },
        Op::SetFlag { id: id(3), flag: Flag::None },
        Op::SetLabel { id: id(2), label: Some(ColorLabel::Blue) },
        Op::SetLabel { id: id(3), label: None },
        Op::SetDevelop { id: id(1), settings: edited(0.5), label: "Exposure".into(), edited: Some("2026-10-11T08:00:00".into()) },
        Op::SetMeta { id: id(1), meta: meta(&["places|italy|ROME|Forum", "Caf\u{e9}"]) },
        Op::SetMeta { id: id(2), meta: Box::default() },
        Op::SetDeleted { id: id(6), deleted: true },
        Op::SetLocal { id: id(5), local: false },
        Op::SetVersions { id: id(1), versions: vec![Version { name: "One".into(), created: "2026-10-11T08:00:00".into(), settings: edited(0.5), auto: false }] },
        Op::SetHistory { id: id(1), history: vec![HistoryStep { label: "Import".into(), settings: edited(0.0) }] },
        Op::PushHistory { id: id(1), step: HistoryStep { label: "Exposure".into(), settings: edited(0.5) } },
        Op::SetHistoryCursor { id: id(1), cursor: Some(0) },
        Op::AddAlbum { album: Album::new(AlbumId(4), "Drafts") },
        Op::AddAlbum { album: Album { folder: true, ..Album::new(AlbumId(5), "Old") } },
        Op::AddAlbum { album: Album { smart: smart(json!({"keywords": ["Family"], "label": "red"})), ..Album::new(AlbumId(6), "Family") } },
        Op::RemoveAlbum { id: AlbumId(4) },
        Op::RenameAlbum { id: AlbumId(1), name: "Journeys".into() },
        Op::MoveAlbum { id: AlbumId(2), parent: Some(AlbumId(5)) },
        Op::SetAlbumOrder { id: AlbumId(3), order: Some(2) },
        Op::SetAlbumPhotos { id: AlbumId(2), photos: vec![id(1), id(2), id(13)] },
        Op::SetAlbumCover { id: AlbumId(2), cover: Some(id(13)) },
        Op::SetAlbumRules { id: AlbumId(3), rules: smart(json!({"ruleSet": {"match": "any", "rules": [{"field": "truncated", "op": "is", "value": true}, {"field": "album", "op": "is", "value": 2}]}})).unwrap() },
        Op::AddStack { stack: Stack { id: StackId(1), photos: vec![id(1), id(2)], collapsed: false } },
        Op::SetStack { id: StackId(1), photos: vec![id(2), id(1), id(3)], collapsed: true },
        Op::AddStack { stack: Stack { id: StackId(2), photos: vec![id(7), id(8)], collapsed: false } },
        Op::RemoveStack { id: StackId(2) },
        Op::SetCaptured { id: id(7), captured: Some("2001-02-03T04:05:06".into()) },
        Op::SetCaptured { id: id(8), captured: None },
        Op::SetAnalysis { id: id(7), analysis: Some(Analysis { sharpness: 50.0, ..Default::default() }) },
        Op::SetFile { id: id(7), file_name: "renamed.jpg".into(), source: Source::File { path: "/Volumes/photos/library/2007/renamed.jpg".into() } },
        Op::Relink { id: id(8), file_name: "found.dng".into(), source: Source::File { path: "/Volumes/photos/library/found.dng".into() }, format: Some("DNG".into()) },
        Op::Relink { id: id(9), file_name: "found.jpg".into(), source: Source::File { path: "/Volumes/photos/library/found.jpg".into() }, format: None },
        Op::SetContent { id: id(9), width: 3024, height: 4032, file_size: 77, content_hash: Some("abc".into()), preview_only: None, preview_checked: String::new(), truncated: false },
        Op::SetContent { id: id(10), width: 10, height: 20, file_size: 78, content_hash: None, preview_only: Some("made up".into()), preview_checked: "0.1.0".into(), truncated: true },
        Op::SetEmbeddedLens { id: id(10), lens: None },
        Op::SetAsShotWb { id: id(10), wb: Some((5200.0, 4.0)) },
        Op::SetLabelName { label: ColorLabel::Red, name: None },
        Op::SetLabelName { label: ColorLabel::Blue, name: Some(" Send to Anna ".into()) },
        Op::SetBrowsed { folder: "/Volumes/photos/other".into(), at: Some("2026-10-11T08:00:00".into()) },
        Op::SetKeyword { path: " places | France ".into(), info: Some(KeywordInfo { synonyms: vec!["Gaul".into()], person: false, ..Default::default() }) },
        Op::SetKeyword { path: "ARCHIVE".into(), info: None },
        Op::SetFolderRecord { folder: "/Volumes/photos/library/2001".into(), record: Some(FolderRecord { label: Some(ColorLabel::Green), made: None }) },
    ];
    for op in ops { l.go(op); }
    // the last photo of a segment, for good, as the app does it; and one that comes back
    let gone = l.c.delete_permanently_ops(id(13));
    l.go(gone);
    let gone = l.c.delete_photos_permanently_ops(&[id(12), id(11)]);
    let back = l.go(gone);
    l.go(back);
    let gone = l.c.delete_permanently_ops(id(12));
    l.go(gone);
    drop(l);
    expected(dir)
}

struct Dice(u64);
impl Dice {
    fn below(&mut self, n: u64) -> u64 {
        self.0 = mix64(self.0.wrapping_add(1));
        self.0 % n
    }
}

/// Changes by dice, some of them undone.
fn random_library(dir: &Path, seed: u64, changes: usize) -> Any<()> {
    let (mut j, c, _) = open(&dir.join("library"))?;
    j.policy.segment_photos = 4;
    j.policy.segment_bytes = 0;
    let mut l = Library { j, c };
    let mut dice = Dice(seed);
    let words = ["Italy", "ITALY", "Italy|Rome", "italy|rome|Forum", "Dog", "dog", "\u{39f}\u{394}\u{39f}\u{3a3}", "\u{3bf}\u{3b4}\u{3bf}\u{3c2}", "Cafe\u{301}", "Caf\u{e9}", " A || B ", "a|b"];
    let mut undo: Vec<Op> = Vec::new();
    let mut done = 0;
    while done < changes {
        if done == changes / 2 { l.j.snapshot(&l.c)?; }
        if done == changes * 3 / 4 { l.j.snapshot(&l.c)?; }
        let pid = PhotoId(dice.below(30) + 1);
        let aid = AlbumId(dice.below(8) + 1);
        let label = ColorLabel::ALL.get(dice.below(7) as usize).copied();
        let keywords: Vec<&str> = (0..dice.below(4)).map(|_| words[dice.below(12) as usize]).collect();
        let op = match dice.below(20) {
            0..=3 => { let mut p = photo(pid.0); p.meta = *meta(&keywords); p.label = label; Op::AddPhoto { photo: Box::new(p) } }
            4 => if dice.below(3) == 0 { l.c.delete_permanently_ops(pid) } else { Op::SetDeleted { id: pid, deleted: dice.below(2) == 0 } },
            5 => Op::SetLocal { id: pid, local: dice.below(4) == 0 },
            6 | 7 => Op::SetMeta { id: pid, meta: meta(&keywords) },
            8 => Op::SetLabel { id: pid, label },
            9 => Op::SetFlag { id: pid, flag: [Flag::None, Flag::Pick, Flag::Reject][dice.below(3) as usize] },
            10 => Op::SetRating { id: pid, rating: dice.below(6) as u8 },
            11 => Op::Relink { id: pid, file_name: "x.jpg".into(), source: Source::File { path: format!("/Volumes/photos/{}/x.jpg", dice.below(9)) }, format: None },
            12 => Op::SetContent { id: pid, width: dice.below(99) as u32, height: 7, file_size: dice.below(999), content_hash: None, preview_only: None, preview_checked: String::new(), truncated: false },
            13 => Op::AddAlbum { album: Album { folder: dice.below(2) == 0, parent: (dice.below(2) == 0).then_some(AlbumId(dice.below(8) + 1)), ..Album::new(aid, format!("Album {done}")) } },
            14 => Op::MoveAlbum { id: aid, parent: (dice.below(3) > 0).then_some(AlbumId(dice.below(8) + 1)) },
            15 => if dice.below(2) == 0 { Op::RemoveAlbum { id: aid } } else { Op::SetAlbumOrder { id: aid, order: Some(3) } },
            16 => Op::SetAlbumPhotos { id: aid, photos: vec![pid] },
            17 => { let k = words[dice.below(12) as usize]; Op::SetKeyword { path: k.into(), info: (dice.below(3) > 0).then(|| KeywordInfo { synonyms: vec!["x".into(); dice.below(3) as usize], ..Default::default() }) } }
            18 => Op::SetLabelName { label: label.unwrap_or(ColorLabel::Red), name: (dice.below(3) > 0).then(|| format!("Name {done}")) },
            _ => match undo.pop() { Some(op) => op, None => continue },
        };
        let op = if dice.below(8) == 0 { Op::Batch { ops: vec![op, Op::SetBrowsed { folder: "/a".into(), at: None }] } } else { op };
        // (what LightCraft refuses never gets into its log)
        if l.c.clone().apply(op.clone()).is_err() { continue; }
        let inverse = l.go(op);
        undo.push(inverse);
        done += 1;
    }
    drop(l);
    expected(dir)
}

/// A library that an earlier build left, opened and closed by this one.
fn upgraded(dir: &Path, files: &[(&str, &str)]) -> Any<()> {
    let library = dir.join("library");
    std::fs::create_dir_all(library.join("segments"))?;
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("src/fixtures");
    for (from, to) in files { std::fs::copy(fixtures.join(from), library.join(to))?; }
    let (j, c, r) = open(&library)?;
    println!("{}: upgraded from {:?}, kept {:?}", dir.display(), r.upgraded_from, r.kept);
    let mut l = Library { j, c };
    let first = l.c.photos().next().unwrap().id;
    l.go(Op::SetLabel { id: first, label: Some(ColorLabel::Yellow) });
    drop(l);
    expected(dir)
}

fn large(dir: &Path, count: u64) -> Any<()> {
    let (mut j, mut c, _) = open(&dir.join("library"))?;
    for start in (1..=count).step_by(10_000) {
        let ops: Vec<Op> = (start..start + 10_000).filter(|id| *id <= count).map(|id| {
            let mut p = photo(id);
            p.source = Source::File { path: format!("/Volumes/photos/library/{}/{:05}/IMG_{id:07}.jpg", 2000 + id % 20, id / 500) };
            p.content_hash = Some(format!("{:064x}", mix64(id)));
            p.meta = *meta(&[["Places|Italy|Rome", "Places|France", "Family|Anna", "Dog"][(id % 4) as usize], ["2019|Summer", "Best"][(id % 2) as usize]]);
            p.meta.lens = "Made Up 24-70mm".into();
            p.meta.shutter = "1/250".into();
            p.meta.iso = Some(100);
            if id % 7 == 0 { p.label = Some(ColorLabel::Green); }
            if id % 10 == 0 { p.develop = edited(0.5); p.history = vec![HistoryStep { label: "Exposure".into(), settings: edited(0.5) }]; }
            Op::AddPhoto { photo: Box::new(p) }
        }).collect();
        for op in &ops { c.apply(op.clone())?; }
        j.append(&ops)?;
        if start % 100_000 == 1 { j.snapshot(&c)?; }
    }
    j.snapshot(&c)?;
    let ops: Vec<Op> = (1..=5_000u64).map(|i| {
        let id = PhotoId(mix64(i) % count + 1);
        if i % 2 == 0 { Op::SetLabel { id, label: Some(ColorLabel::Blue) } } else { Op::SetMeta { id, meta: meta(&["Places|Spain", "Family"]) } }
    }).collect();
    for op in &ops { c.apply(op.clone())?; }
    j.append(&ops)?;
    Ok(())
}

fn main() -> Any<()> {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let base = Path::new(&args[0]);
    if let Some(count) = args.get(1) { return large(base, count.parse()?); }
    log_library(&base.join("log"))?;
    random_library(&base.join("random-1"), 1, 400)?;
    random_library(&base.join("random-2"), 2, 400)?;
    upgraded(&base.join("upgraded"), &[("v14-catalog.snap.json", "catalog.snap"), ("v14-catalog.log.jsonl", "catalog.log")])?;
    upgraded(&base.join("earlier-build"), &[("b7248-catalog.snap.json", "catalog.snap"), ("b7248-segments-1-0.json", "segments/1-0.json")])?;
    if base.join("snapshot").exists() { expected(&base.join("snapshot"))?; }
    Ok(())
}
