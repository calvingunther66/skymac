import Foundation
import Testing

@testable import SkymacCore

/// Sentences that a rule must take, and more that it must leave to Claude.
@Suite struct QuickRulesTests {
    private static func app(_ name: String, _ names: String...) -> AppName { AppName(file: name + ".app", names: names) }
    private static let notes = app("Notes"), chrome = app("Google Chrome"), edit = app("TextEdit"), whats = app("WhatsApp"), music = app("Music"), store = app("App Store")
    private static let memos = app("VoiceMemos", "Voice Memos"), code = app("Visual Studio Code"), mail = app("Mail"), calendar = app("Calendar"), photos = app("Photos")
    private static let cash = app("Cash App"), draw = app("draw.io")
    private static let apps = [notes, chrome, edit, whats, music, store, memos, code, mail, calendar, photos, cash, draw, app("Double", "Twin"), app("Twin")]

    private static func opens(_ app: AppName) -> QuickRequest { .open(app, isSwitch: false) }

    static let quick: [(String, QuickRequest)] = [
        ("Open Notes", opens(notes)), ("Open Notes.", opens(notes)), ("open notes!", opens(notes)), ("Open “Notes”.", opens(notes)), ("  Open   Notes  ", opens(notes)),
        ("Hey, can you open Notes?", opens(notes)), ("Could you please open Notes, please.", opens(notes)), ("Hey skymac, open Notes for me. Thanks!", opens(notes)),
        ("OK. Open Notes.", opens(notes)), ("Please launch Notes", opens(notes)), ("Open up Notes", opens(notes)), ("Open the Notes app", opens(notes)), ("Open Notes app", opens(notes)),
        ("Open Chrome.", opens(chrome)), ("Open Google Chrome", opens(chrome)), ("Open the Chrome app", opens(chrome)), ("Open text edit", opens(edit)),
        ("Open What’s App.", opens(whats)), ("Open Music.", opens(music)), ("Open App Store", opens(store)), ("Open the App Store app", opens(store)),
        ("Open Voice Memos", opens(memos)), ("Open VoiceMemos", opens(memos)), ("Open VS Code", opens(code)), ("Open Cash App", opens(cash)), ("Open the Cash App", opens(cash)),
        // An app that is called like an address. "Go to" is for the address.
        ("Open draw.io", opens(draw)), ("Open draw dot io", .address("https://draw.io")), ("Go to draw.io", .address("https://draw.io")),
        ("Switch to Mail.", .open(mail, isSwitch: true)), ("Switch over to Chrome", .open(chrome, isSwitch: true)),
        ("Open example.com", .address("https://example.com")), ("Go to Example.com.", .address("https://example.com")), ("Open example dot com", .address("https://example.com")),
        ("Visit www dot example dot co dot uk", .address("https://www.example.co.uk")), ("Go to example.com/News", .address("https://example.com/News")),
        ("Go to example dot com slash news", .address("https://example.com/news")), ("open HTTPS://Example.com/a?b=c", .address("https://example.com/a?b=c")),
        ("Open http://example.md", .address("http://example.md")),
        ("Scroll down.", .scroll(.down)), ("Scroll up", .scroll(.up)), ("Scroll to the top", .scroll(.top)), ("Please scroll to the bottom.", .scroll(.bottom)),
        ("Press Reply", .press("Reply", nil)), ("Press Reply.", .press("Reply", nil)), ("Click on Reply", .press("Reply", nil)), ("Press “Reply All”", .press("Reply All", nil)),
        ("Press the Reply button", .press("Reply", .button)), ("Click the Sign In link", .press("Sign In", .link)), ("Press the Delete button.", .press("Delete", .button)),
        ("Tap Save As…", .press("Save As", nil)), ("Press Send", .press("Send", nil)),
        ("Push the Reply button", .press("Reply", .button)),
        ("Go back.", .browse(.back)), ("Go forward", .browse(.forward)), ("Open a new tab.", .browse(.newTab)), ("New tab", .browse(.newTab)), ("Reload this page", .browse(.reload)),
        ("Refresh.", .browse(.reload)),
        ("What time is it?", .time), ("What’s the time?", .time), ("Hey, can you tell me what time it is?", .time), ("What day is it today?", .date), ("What’s the date?", .date),
        ("Stop.", .stop), ("Cancel", .stop), ("Never mind.", .stop), ("Please stop!", .stop),
    ]

    @Test(arguments: quick) func takes(text: String, request: QuickRequest) {
        #expect(QuickRules.read(text, apps: Self.apps) == request)
    }

    static let others = [
        "", " ", ".", "Please.", "Hey", "Thanks", "Notes", "Notes.", "Chrome", "Yes", "Yes.", "No", "OK", "The second one", "The first", "Mail, please", "example.com", "Reply", "Down",
        // More than one wish.
        "Open Notes and write a list", "Open Notes and Mail", "Open Notes, Mail", "Open Notes. Open Mail.", "Open Notes then Mail", "Open Notes, then scroll down", "Open Notes & Mail",
        "Open Notes - write a list", "Open Notes\nOpen Mail", "Scroll down and up", "Scroll down and press Reply", "Go back and reload", "Go to example.com and scroll down",
        "Open Notes write a list", "Press Reply and say thanks", "Press Reply, then Send", "What time is it and what day is it?", "Stop and open Notes", "Open a new tab and go to example.com",
        "Open Notes. It is slow.", "No, open Notes", "Wait, open Notes", "Actually open Notes",
        // Something pointed at, a condition or a doubt.
        "Open it", "Open that", "Open this", "Open that app", "Press it", "Press that button", "Click this", "Stop it", "Stop that", "Cancel that", "Open Notes if it is closed",
        "Open Notes when I’m back", "Open Notes again", "Press Reply twice", "Press Reply when it loads", "Maybe open Notes", "Should I open Notes?", "Can Notes open PDFs?",
        "Don’t open Notes", "Do not open Notes", "Could you not open Notes", "Don’t stop", "Why did Notes open?", "Did you open Notes?",
        // A thing, not the app.
        "Open the notes", "Open the notes from yesterday", "Open my notes", "Open a note", "Open my mail", "Open the mail from Ana", "Open Mail and find Ana", "Open the calendar", "Open the App Store",
        "Open my photos from Rome", "Open Music by Bach", "Open the App", "Open the app", "Open app", "Open Notes in the background", "Open Notes on the left", "Open Notes twice",
        "Open the document", "Open the file report.pdf", "Open report.pdf", "Open README.md", "Open setup.app", "Open run.sh", "Open archive.zip", "Open Downloads", "Open the Downloads folder",
        "Open ~/Documents", "Open /etc/hosts", "Open System Settings", "Open settings", "Open Wi-Fi settings", "Open the door", "Open Xyzzy", "Open Note", "Open Not", "Open N",
        "Open Google", "Open Code", "Open Drive", "Open Docs", "Open Studio", "Open Twin", "Open an email to Ana", "Open a window", "Open a new window", "Open the second tab",
        "Launch", "Open", "Launch the rocket", "Launch example.com", "Switch to dark mode", "Switch to the second tab", "Switch to the other window", "Switch to English", "Start Music",
        "Start Notes", "Show me Notes", "Go to Notes", "Go to Photos", "Go to the top", "Go home", "Go to the next page", "Go to bed",
        // No address, or not said as one.
        "Go to example", "Go to example dot", "Go to dot com", "Open example.xyzzy", "Open example..com", "Open -example.com", "Open ana@example.com", "Open https://ana:pw@example.com",
        "Open https://ana@example.com", "Open mailto:ana@example.com", "Open file:///etc/hosts", "Open javascript:alert(1)", "Open ftp://example.com", "Open x-apple.systempreferences:com.apple",
        "Open exämple.com", "Open example.com in Chrome", "Open example.com for the news", "Open the example.com page", "Openexample.com", "Open localhost", "Open 1.5", "Open 192.168.1.1",
        "Open example.com:8080", "Open example.com?q=secret", "What is example.com?", "Go to example.com or example.org", "Look at example.com",
        // Scrolling that says more.
        "Scroll", "Scroll down a lot", "Scroll down twice", "Scroll down more", "Scroll left", "Scroll to the end of chapter two", "Scroll down in Mail", "Scroll down until you see the price",
        "Scroll down slowly", "Scroll through it", "Scroll to the comments", "Keep scrolling", "How do I scroll down?",
        // Keys, positions and what has no name.
        "Press Return", "Press Enter", "Press Escape", "Press the Return key", "Press Command S", "Press F5", "Press Shift Tab", "Press Delete", "Press space", "Press down", "Press 7",
        "Press 7 8 9", "Press 42", "Press x", "Press", "Press the button", "Press a button", "Press the first mail", "Press the red one", "Press the Reply", "Press Reply in it", "Click",
        "Click here and there", "Click button", "Hit Reply", "Double click Reply", "Right click Reply", "Press and hold Reply", "Hold Reply", "Press Terms and Conditions", "Don’t press Reply",
        "Press " + String(repeating: "a", count: 80),
        // In many apps that is about git, also where a tab has the name.
        "Push code", "Push the code", "Push changes", "Push my changes", "Push to main", "Push the commit", "Push Reply", "Push", "Push it",
        // Left out on purpose.
        "Close Notes", "Quit Notes", "Quit", "Close", "Close the tab", "Close tab", "Type hello", "Write hello", "Delete the file", "Send it", "Send the mail", "Save", "Undo", "Copy", "Paste",
        "Turn up the volume", "Mute", "Play Music", "Pause", "Pay Ana", "Buy milk", "Turn on Wi-Fi", "Lock the screen", "Restart", "Empty the trash", "Move the file to the desktop",
        "Zoom in", "Next tab", "Find milk", "Search for milk", "Minimize Notes",
        // Other meanings.
        "Forward", "Forward this to Ana", "Go back to Notes", "Go back to the first page", "Go back two pages", "Back up my Mac", "Reload Notes", "Refresh my memory", "New tab with example.com",
        "New note", "Reload it", "What time is it in Tokyo?", "What time is the meeting?", "What’s the time in Rome", "What time will it be in an hour?", "What’s the date of the meeting?",
        "What day is Christmas?", "What day was it yesterday?", "What’s the date tomorrow?", "Time", "Date", "How much time is left?", "Set a timer", "Stop the timer", "Stop the music",
        "Stop listening", "Cancel the meeting", "Cancel my order", "Cancel it", "Never mind the noise", "Never mind, open Notes", "Never stop",
        "Hey Claude, open Notes", "Ask Claude to open Notes", "Tell Ana to open Notes", "Öffne Notes", "Ouvre Notes", "Abre Notes", "Öffne bitte Notizen",
        String(repeating: "please ", count: 60) + "open Notes",
    ]

    @Test(arguments: others) func leavesToClaude(text: String) {
        #expect(QuickRules.read(text, apps: Self.apps) == nil)
    }

    @Test func aNameThatTwoAppsHaveMeansNone() {
        #expect(QuickRules.read("Open Double", apps: Self.apps) == Self.opens(AppName(file: "Double.app", names: ["Twin"])))
        #expect(QuickRules.read("Open Twin", apps: Self.apps) == nil)
        // An app that is really called so comes before the short name of another.
        let word = AppName(file: "Word.app")
        let office = AppName(file: "Microsoft Word.app")
        #expect(QuickRules.read("Open Word", apps: [word, office]) == Self.opens(word))
        #expect(QuickRules.read("Open Word", apps: [office]) == Self.opens(office))
        #expect(QuickRules.read("Open Word", apps: []) == nil)
    }

    @Test func onlyThePlainWordStopsInAnAnswer() {
        for text in ["Stop", "stop.", "Please stop!"] { #expect(QuickRules.isStop(text), "\(text)") }
        for text in ["Cancel", "Never mind", "Stop it", "Stop the first one", "Yes", ""] { #expect(!QuickRules.isStop(text), "\(text)") }
    }

    @Test func tellsTheTimeAndTheDate() throws {
        let (now, zone) = (Date(timeIntervalSince1970: 1_798_251_120), try #require(TimeZone(identifier: "UTC")))
        func answer(_ request: QuickRequest, _ locale: String) -> String? {
            QuickRules.answer(request, now: now, locale: Locale(identifier: locale), zone: zone)?.replacing("\u{202F}", with: " ")
        }
        #expect(answer(.time, "en_US") == "It is 2:12 AM.")
        #expect(answer(.time, "en_GB") == "It is 02:12.")
        #expect(answer(.date, "en_US") == "It is Saturday, December 26.")
        #expect(answer(.date, "de_DE") == "It is Saturday, December 26.")
        #expect(answer(.stop, "en_US") == nil)
    }
}
