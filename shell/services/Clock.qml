pragma Singleton

import QtQuick
import Quickshell

// Time and the date for the island: Gregorian in English everywhere, the
// Persian (Solar Hijri) one where the bar section asks for it, which the
// machine layer does in Asia/Tehran's time zone (ADR 0138).
Singleton {
    id: root

    SystemClock {
        id: clock
        precision: SystemClock.Minutes
    }

    readonly property date now: clock.date
    // The bar section (ADR 0028 layers): "clock" is a Qt time format.
    readonly property string time: Qt.formatTime(now, Layers.bar.clock || "HH:mm")
    readonly property var jalali: toJalali(now.getFullYear(), now.getMonth() + 1, now.getDate())
    readonly property string dateFa: weekdaysFa[now.getDay()] + " " + digitsFa(jalali[2]) + " " + monthsFa[jalali[1] - 1]
    // English whatever the system's locale: the UI is English (ADR 0138).
    readonly property string dateEn: now.toLocaleDateString(Qt.locale("en_US"), "ddd d MMM")
    // The whole day, for the menu's greeting (ADR 0245): Sunday 20 December.
    readonly property string dayEn: now.toLocaleDateString(Qt.locale("en_US"), "dddd d MMMM")

    readonly property var weekdaysFa: ["یکشنبه", "دوشنبه", "سه‌شنبه", "چهارشنبه", "پنجشنبه", "جمعه", "شنبه"]
    readonly property var monthsFa: ["فروردین", "اردیبهشت", "خرداد", "تیر", "مرداد", "شهریور", "مهر", "آبان", "آذر", "دی", "بهمن", "اسفند"]

    function digitsFa(n) {
        return String(n).replace(/[0-9]/g, d => "۰۱۲۳۴۵۶۷۸۹"[d]);
    }

    // Gregorian to Solar Hijri, the arithmetic (33-year cycle) method.
    // Checked against Nowruz 1403, 1404, 1405, 1406 and 2026-11-27 = 6 Azar 1405.
    function toJalali(gy, gm, gd) {
        const gdm = [0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334];
        const gy2 = gm > 2 ? gy + 1 : gy;
        let days = 355666 + 365 * gy + Math.floor((gy2 + 3) / 4) - Math.floor((gy2 + 99) / 100)
            + Math.floor((gy2 + 399) / 400) + gd + gdm[gm - 1];
        let jy = -1595 + 33 * Math.floor(days / 12053);
        days %= 12053;
        jy += 4 * Math.floor(days / 1461);
        days %= 1461;
        if (days > 365) {
            jy += Math.floor((days - 1) / 365);
            days = (days - 1) % 365;
        }
        let jm, jd;
        if (days < 186) {
            jm = 1 + Math.floor(days / 31);
            jd = 1 + days % 31;
        } else {
            jm = 7 + Math.floor((days - 186) / 30);
            jd = 1 + (days - 186) % 30;
        }
        return [jy, jm, jd];
    }
}
