# ADR 0334: A one-time code at a touch, in every language

- Status: proposed (2026-12-26)
- Date: 2026-12-26
- Builds on: ADR 0194 (notifications in the shell: a code to copy), ADR 0207 (the centre offers it as words), ADR 0329 (the clipboard's history, secrets), ADR 0190 (the shell's own text is English)
- Changes: `shell/services/Notify.js` (`codes`, `asciiDigits`), `shell/services/ClipboardLogic.js` (`asCode`), `shell/services/Clipboard.qml` (`expectCode`), `shell/services/Notifications.qml` (`copy`), `tests/shell_notifications_test.sh`, `tests/shell_clipboard_test.sh`

## Context

Alpha 3, item 6.2 (its code-copy part). The daily pain: a sign-in or a
bank payment waits for a code, the code arrives in a notification, and
the person reads it and types it digit by digit. ADR 0194 already offers
"Copy 482913" on the card and in the centre, but only for English words,
and only for the digits 0 to 9. So for the people Simurvan is made for
first it offered nothing: a bank's "ramz-e pouya" (dynamic password) or a
shop's "code-e ta'yid" come in Persian words with Persian digits, and the
codes from German, Spanish, Russian, Turkish, Chinese or Japanese senders
came in words it did not know. And a code copied went into the
clipboard's history like any words, written to its file.

## Decision

1. **The words, in the languages codes come in.** Besides the English
   ones: Persian and Arabic ("code" with either kaf, "ramz", "kod"),
   German and Dutch compounds ending in -code, the Scandinavian and
   Turkish kod forms, Spanish and Portuguese codigo, Italian codice,
   French code, Russian kod and parol, Chinese, Japanese and Korean
   (验证码, コード, 인증번호 and their kin). The German, Dutch and
   Scandinavian compounds are a fixed list of the ones that mean a code to
   type, never any word ending in -code (Xcode, VSCode, Unicode, a
   barcode). "Ihr Code", "Votre code", "Tu codigo" are codes; "VS Code"
   is still a name.
2. **The digits as they are written.** Persian, Arabic-Indic and
   full-width digits are read as 0 to 9 before looking, and the code
   copied is always the plain digits a sign-in field takes.
3. **Each number is named by its own sentence.** The summary is a
   sentence of its own, so a sender's name (Bank Melli, National Bank)
   never decides the body's numbers; a summary that is only a code's name
   ("Security code") heads the body's first sentence when that names
   nothing. A number is named by the nearest naming words before it in
   its sentence, else the nearest after it ("G-482913 is your code"),
   within 40 characters; it is a code only when those are code words. A
   code word in a phrase that names something else ("tracking code",
   "national code", as whole words: never "border", never "Bank Melli")
   names that. So "OTP 482913. Tracking code 123456" offers only 482913.
   A sentence that is only a code's label with no number ("Your
   verification code is:") heads the next sentence when that one names
   nothing, once: a carried heading is never renewed. A code word inside a
   longer word of its own script (the Persian and Russian words for
   barcode) is not one; the Arabic article and the prepositions joined to
   it are not a longer word (al-ramz, al-kod are the word). The naming words are matched by one sorted pass
   and binary search, so a long body costs time in its length, not in
   words times words (176 KB of code and naming words: milliseconds).
   A parcel's tracking code, a national or postal code, an order, a bill
   or invoice, in Persian and English, is never offered; nor, beside the
   code, a card's last digits
   ("card 5678", "**5678", "ending 5678"), an amount (before a rial, a
   toman, a dollar sign) or a time. A wrong guess is still worse than
   none (ADR 0194), and at most two codes are offered.
4. **A code copied is a secret in the clipboard's history.** The card's
   Copy tells the history first (`Clipboard.expectCode`); the copy that
   comes back from the clipboard within 5 s with the same words is kept
   as a secret (ADR 0329): masked, never written to the file, gone after
   a minute. Each Copy waits on its own until it comes back, so two codes
   copied quickly are both secrets; a secret copied again within its
   minute (from the history, or the same words) stays one. The same
   words copied by hand after that are what they are.
5. **The shell's own text stays English** (ADR 0190): the Persian and
   Arabic words are written as escapes in `Notify.js`.

Nothing new on the screen: the button is ADR 0194's. Renders of the real
shell with a Persian bank message and a Google code, at scale 1 (night)
and 2 (porcelain), were reviewed.

## Consequences

- A code in a language not listed is still not offered; adding one is a
  word in `CODE_WORDS` and a line in the test.
- Not checked: real senders' messages on a real machine (bank apps,
  KDE Connect relays of phone SMS), and the copy pasted into a real
  sign-in page.
