// Units.js's amount fields against Qt's own locale data (#140): "." and "," both work as the
// decimal mark wherever the app runs, and what isn't an amount, including a figure that reads
// either way, is refused in words, never guessed. The fields keep every key typed (no
// validator): tests/amounts.mjs and tests/transfer.mjs type into them. Run by
// `nix flake check` (checks.<system>.units in flake.nix).
import QtQuick
import QtTest

import "../../src/qml/Units.js" as Units

TestCase {
    name: "Units"

    readonly property var es: Qt.locale("es_ES")
    readonly property var de: Qt.locale("de_DE")
    readonly property var en: Qt.locale("en_US")
    readonly property var fr: Qt.locale("fr_FR")
    readonly property var ch: Qt.locale("de_CH")
    readonly property var ar: Qt.locale("ar_EG")

    function lepta(text, loc) {
        return Units.toLepta(Units.normalizeInput(text, loc))
    }

    function test_localesAreWhatTheseTestsAssume() {
        compare(es.decimalPoint, ",")
        compare(es.groupSeparator, ".")
        compare(de.decimalPoint, ",")
        compare(en.decimalPoint, ".")
        compare(en.groupSeparator, ",")
        compare(fr.decimalPoint, ",")
        verify(fr.groupSeparator !== "." && fr.groupSeparator !== ",")
        compare(ch.decimalPoint, ".")
        compare(ar.decimalPoint, "٫")
    }

    // #140: on a Spanish system the "." of "0.01" was dropped, and "001" sent 1 TestToken.
    function test_eitherMarkIsTheDecimalMark_data() {
        return [
            { tag: "es 0.01", loc: es, text: "0.01", lepta: "10000000" },
            { tag: "es 0,01", loc: es, text: "0,01", lepta: "10000000" },
            { tag: "de 1.5", loc: de, text: "1.5", lepta: "1500000000" },
            { tag: "de 1,5", loc: de, text: "1,5", lepta: "1500000000" },
            { tag: "en 0,01", loc: en, text: "0,01", lepta: "10000000" },
            { tag: "en 0.01", loc: en, text: "0.01", lepta: "10000000" },
            { tag: "fr 0.01", loc: fr, text: "0.01", lepta: "10000000" },
            { tag: "fr 0,01", loc: fr, text: "0,01", lepta: "10000000" },
            { tag: "de_CH 0,01", loc: ch, text: "0,01", lepta: "10000000" },
            { tag: "ar 1٫5", loc: ar, text: "1٫5", lepta: "1500000000" },
            { tag: "ar 1.5", loc: ar, text: "1.5", lepta: "1500000000" },
            { tag: "es 12", loc: es, text: "12", lepta: "12000000000" },
            { tag: "es ,5", loc: es, text: ",5", lepta: "500000000" },
            { tag: "es 3.", loc: es, text: "3.", lepta: "3000000000" },
            { tag: "every lepta", loc: es, text: "0,000000001", lepta: "1" },
        ]
    }
    function test_eitherMarkIsTheDecimalMark(row) {
        compare(lepta(row.text, row.loc), row.lepta)
        compare(Units.inputError(row.text, row.loc), "")
    }

    // A mark other than the decimal mark, three digits after it, more than zeros before.
    function test_aFigureThatReadsEitherWayIsAsked_data() {
        return [
            { tag: "es 1.000", loc: es, text: "1.000", message: "1.000 could be 1 or 1000. Type the one you mean." },
            { tag: "es 1.500", loc: es, text: "1.500", message: "1.500 could be 1,5 or 1500. Type the one you mean." },
            { tag: "de 12.345", loc: de, text: "12.345", message: "12.345 could be 12,345 or 12345. Type the one you mean." },
            { tag: "en 1,000", loc: en, text: "1,000", message: "1,000 could be 1 or 1000. Type the one you mean." },
            { tag: "en 1,250", loc: en, text: "1,250", message: "1,250 could be 1.25 or 1250. Type the one you mean." },
            { tag: "en 01,000", loc: en, text: "01,000", message: "01,000 could be 1 or 1000. Type the one you mean." },
            // Grouped with neither mark, and still read this way by many.
            { tag: "fr 1.000", loc: fr, text: "1.000", message: "1.000 could be 1 or 1000. Type the one you mean." },
            { tag: "de_CH 1,000", loc: ch, text: "1,000", message: "1,000 could be 1 or 1000. Type the one you mean." },
            { tag: "ar 1.500", loc: ar, text: "1.500", message: "1.500 could be 1٫5 or 1500. Type the one you mean." },
            { tag: "ar 1,500", loc: ar, text: "1,500", message: "1,500 could be 1٫5 or 1500. Type the one you mean." },
        ]
    }
    function test_aFigureThatReadsEitherWayIsAsked(row) {
        compare(Units.inputError(row.text, row.loc), row.message)
        compare(Units.normalizeInput(row.text, row.loc), "")
        compare(lepta(row.text, row.loc), "")
    }

    // Read as written: the locale's decimal mark, other than three digits, only zeros before.
    function test_whatReadsOneWayIsAccepted_data() {
        return [
            { tag: "es 1,000", loc: es, text: "1,000", lepta: "1000000000" },
            { tag: "en 1.000", loc: en, text: "1.000", lepta: "1000000000" },
            { tag: "fr 1,000", loc: fr, text: "1,000", lepta: "1000000000" },
            { tag: "de_CH 1.000", loc: ch, text: "1.000", lepta: "1000000000" },
            { tag: "ar 1٫000", loc: ar, text: "1٫000", lepta: "1000000000" },
            { tag: "es 0.500", loc: es, text: "0.500", lepta: "500000000" },
            { tag: "es .500", loc: es, text: ".500", lepta: "500000000" },
            { tag: "es 1.50", loc: es, text: "1.50", lepta: "1500000000" },
            { tag: "es 1.5000", loc: es, text: "1.5000", lepta: "1500000000" },
        ]
    }
    function test_whatReadsOneWayIsAccepted(row) {
        compare(Units.inputError(row.text, row.loc), "")
        compare(lepta(row.text, row.loc), row.lepta)
    }

    // Digit grouping and a tenth decimal: no amount, with the reason.
    function test_groupingIsRefused_data() {
        const grouping = "Use one decimal mark, with no digit grouping."
        return [
            { tag: "en 1,000.50", loc: en, text: "1,000.50", message: grouping },
            { tag: "en 1,000,000", loc: en, text: "1,000,000", message: grouping },
            { tag: "es 1.000.000", loc: es, text: "1.000.000", message: grouping },
            { tag: "es 1.000,5", loc: es, text: "1.000,5", message: grouping },
            { tag: "hi 1,00,000", loc: Qt.locale("hi_IN"), text: "1,00,000", message: grouping },
            { tag: "a 10th decimal", loc: es, text: "0,0000000001",
              message: "No more than 9 digits after the decimal mark." },
        ]
    }
    function test_groupingIsRefused(row) {
        compare(Units.inputError(row.text, row.loc), row.message)
        compare(Units.normalizeInput(row.text, row.loc), "")
        compare(lepta(row.text, row.loc), "")
    }

    // Anything but digits and marks. A validator used to drop these as they were typed: "-1"
    // left 1, "1e3" 13, and Arabic's decimal mark on a Spanish system "0٫01" left 1.
    function test_otherCharacters_data() {
        return [
            { tag: "minus", text: "-1" },
            { tag: "exponent", text: "1e3" },
            { tag: "negative exponent", text: "1e-3" },
            { tag: "another locale's mark", text: "0٫01" },
            { tag: "space", text: "1 000" },
            { tag: "apostrophe", text: "1'000" },
            { tag: "symbol", text: "5 TestToken" },
            { tag: "letters", text: "abc" },
        ]
    }
    function test_otherCharacters(row) {
        compare(Units.inputError(row.text, es), "Only digits and one decimal mark.")
        compare(Units.normalizeInput(row.text, es), "")
        compare(Units.normalizeInput(row.text, en), "")
    }

    function test_anEmptyFieldSaysNothing() {
        compare(Units.inputError("", es), "")
        compare(Units.normalizeInput("", es), "")
        compare(lepta("", es), "")
    }

    // A prefilled field (the auto-claim threshold) holds a figure its own check takes.
    function test_formatInputReadsBack_data() {
        return [
            { tag: "es 0.1", loc: es, lepta: "100000000", text: "0,1" },
            { tag: "es 1000", loc: es, lepta: "1000000000000", text: "1000" },
            { tag: "es 1234.5", loc: es, lepta: "1234500000000", text: "1234,5" },
            { tag: "en 1000", loc: en, lepta: "1000000000000", text: "1000" },
            { tag: "de 12345.678", loc: de, lepta: "12345678000000", text: "12345,678" },
        ]
    }
    function test_formatInputReadsBack(row) {
        compare(Units.formatInput(row.lepta, row.loc), row.text)
        compare(Units.inputError(row.text, row.loc), "")
        compare(lepta(Units.formatInput(row.lepta, row.loc), row.loc), row.lepta)
    }

    // Why the prefill can't be formatPlain(): grouped, 1000 tokens reads either way.
    function test_groupedFiguresAreTheAskedOnes() {
        compare(Units.formatPlain("1000000000000", en), "1,000")
        compare(Units.normalizeInput(Units.formatPlain("1000000000000", en), en), "")
    }
}
