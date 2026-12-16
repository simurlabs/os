pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Hyprland

// The keyboard (ADR 0190): the layouts chosen, the one typing now, the key
// that switches, and every layout the system knows (read only when the
// Keyboard panel asks). `simurvan keyboard` does the work: it checks a
// choice against the system's list, applies it and keeps it.
Singleton {
    id: root

    // [{ layout, variant }], in order; the first is the one at start.
    property var layouts: []
    property string switchKey: ""
    property int repeatRate: 35
    property int repeatDelay: 250
    property int active: 0
    property string error: ""
    property bool busy: false

    // Every layout and switch: { layouts: [{layout, variant, title}], switches: [...] }.
    property var catalogue: ({ layouts: [], switches: [] })
    readonly property bool hasCatalogue: catalogue.layouts.length > 0

    readonly property var current: layouts.length > 0 ? layouts[Math.min(active, layouts.length - 1)] : null
    readonly property string currentShort: current ? shortOf(current.layout) : ""

    // Two letters for the bar: the language more than the code.
    readonly property var shorts: ({ us: "EN", gb: "EN", ir: "FA", af: "FA", ara: "AR", iq: "AR", sy: "AR",
        tr: "TR", az: "AZ", ku: "KU", de: "DE", fr: "FR", es: "ES", it: "IT", ru: "RU", ua: "UA",
        cn: "ZH", jp: "JA", kr: "KO", il: "HE", gr: "EL", "in": "HI", pk: "UR", am: "HY", ge: "KA" })
    function shortOf(code) { return shorts[code] || code.slice(0, 2).toUpperCase(); }

    // Persian names, so "فارسی" or "عربی" finds its layout in the panel.
    readonly property var namesFa: ({ us: "انگلیسی آمریکا", gb: "انگلیسی بریتانیا", ir: "فارسی", af: "دری پشتو افغانستان",
        ara: "عربی", iq: "عربی عراق", tr: "ترکی", az: "ترکی آذربایجانی", ku: "کردی", de: "آلمانی", fr: "فرانسوی",
        es: "اسپانیایی", it: "ایتالیایی", ru: "روسی", ua: "اوکراینی", cn: "چینی", jp: "ژاپنی", kr: "کره‌ای",
        il: "عبری", gr: "یونانی", "in": "هندی", pk: "اردو", am: "ارمنی", ge: "گرجی", pt: "پرتغالی", br: "پرتغالی برزیل",
        nl: "هلندی", se: "سوئدی", no: "نروژی", dk: "دانمارکی", fi: "فنلاندی", pl: "لهستانی", cz: "چکی", hu: "مجاری",
        ro: "رومانیایی", bg: "بلغاری", rs: "صربی", hr: "کرواتی", th: "تایلندی", vn: "ویتنامی", id: "اندونزیایی",
        my: "مالایی", tj: "تاجیکی", uz: "ازبکی", kz: "قزاقی", tm: "ترکمنی", bd: "بنگالی" })
    function titleOf(l) {
        const hit = catalogue.layouts.find(c => c.layout === l.layout && c.variant === (l.variant || ""));
        return hit ? hit.title : l.layout + (l.variant ? " (" + l.variant + ")" : "");
    }
    // Search the system's list: English title, code, or Persian name.
    function search(q) {
        const s = q.trim().toLowerCase();
        if (s === "") return [];
        const chosen = l => root.layouts.some(c => c.layout === l.layout && (c.variant || "") === l.variant);
        const scored = [];
        for (const l of catalogue.layouts) {
            if (chosen(l)) continue;
            const t = l.title.toLowerCase(), fa = namesFa[l.layout] || "";
            let score = 0;
            if (l.layout === s && l.variant === "") score = 100;
            else if (t.startsWith(s)) score = 60 - (l.variant === "" ? 0 : 5);
            else if (fa !== "" && fa.indexOf(q.trim()) >= 0) score = 55 - (l.variant === "" ? 0 : 5);
            else if (t.indexOf(s) >= 0) score = 30;
            else if (l.variant.indexOf(s) >= 0) score = 20;
            if (score > 0) scored.push([score, l]);
        }
        scored.sort((a, b) => b[0] - a[0] || a[1].title.localeCompare(b[1].title));
        return scored.slice(0, 30).map(x => x[1]);
    }

    function arg(l) { return "--layout=" + l.layout + (l.variant ? ":" + l.variant : ""); }
    function apply(list, extra) {
        root.error = "";
        root.busy = true;
        setter.command = ["simurvan", "keyboard", "set"].concat(list.map(arg)).concat(extra || []);
        setter.running = true;
    }
    function add(l) {
        if (layouts.length >= 4) { root.error = "At most four layouts at once"; return; }
        apply(layouts.concat([{ layout: l.layout, variant: l.variant || "" }]));
    }
    function remove(i) {
        if (layouts.length <= 1) return;
        const next = layouts.slice();
        next.splice(i, 1);
        apply(next);
    }
    function move(i, by) {
        const j = i + by;
        if (j < 0 || j >= layouts.length) return;
        const next = layouts.slice();
        const t = next[i]; next[i] = next[j]; next[j] = t;
        apply(next);
    }
    function setSwitch(option) { apply(layouts, ["--switch=" + option]); }
    function setRepeat(rate, delay) { apply(layouts, ["--repeat-rate=" + rate, "--repeat-delay=" + delay]); }
    function next() { if (layouts.length > 1) nexter.running = true; }
    function refresh() { if (!getter.running) getter.running = true; }
    function loadCatalogue() { if (!hasCatalogue && !lister.running) lister.running = true; }

    Process {
        id: getter
        command: ["simurvan", "keyboard", "get"]
        running: true
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const j = JSON.parse(text);
                    root.layouts = j.layouts.map(p => ({ layout: p[0], variant: p[1] }));
                    root.switchKey = j.switch;
                    root.repeatRate = j.repeat_rate;
                    root.repeatDelay = j.repeat_delay;
                    root.active = j.active;
                } catch (e) {}
            }
        }
    }
    Process {
        id: lister
        command: ["simurvan", "keyboard", "list"]
        stdout: StdioCollector {
            onStreamFinished: { try { root.catalogue = JSON.parse(text); } catch (e) {} }
        }
    }
    Process {
        id: setter
        stderr: StdioCollector { id: setterErr }
        onExited: code => {
            root.busy = false;
            if (code !== 0) root.error = setterErr.text.replace(/^error: /, "").trim() || "Could not change the keyboard";
            root.refresh();
        }
    }
    Process {
        id: nexter
        command: ["simurvan", "keyboard", "next"]
        onExited: root.refresh()
    }
    // Hyprland says when the layout typing changes (Alt+Shift, a click).
    Connections {
        target: Hyprland
        function onRawEvent(event) {
            if (event.name === "activelayout") root.refresh();
        }
    }
}
