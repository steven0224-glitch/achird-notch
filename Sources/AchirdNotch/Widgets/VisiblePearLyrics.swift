import AchirdCore
import AppKit
import ApplicationServices

/// Reads only the original lyrics pane already open in the Pear player.
enum VisiblePearLyrics {
    static func read(for track: LyricsTrack) async -> String? {
        guard track.youtubeVideoID != nil, AXIsProcessTrusted(), !Task.isCancelled else { return nil }
        let pid = await MainActor.run {
            NSRunningApplication.runningApplications(withBundleIdentifier: PearClient.bundleID)
                .first { !$0.isHidden && !$0.isTerminated }?.processIdentifier
        }
        guard let pid else { return nil }
        let worker = Task.detached(priority: .utility) { () -> String? in
            let app = AXUIElementCreateApplication(pid)
            let deadline = ContinuousClock.now + .milliseconds(650)
            let reader = PearLyricsReader<AXUIElement> { element, name in
                guard !Task.isCancelled, ContinuousClock.now < deadline else { return nil }
                AXUIElementSetMessagingTimeout(element, 0.07)
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
                return value
            }
            let windows = reader.attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
            guard windows.count == 1, let window = windows.first,
                  reader.attribute(window, kAXMinimizedAttribute) as? Bool == false else { return nil }
            return reader.lyrics(in: window, for: track)
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}

/// Chromium exposes the YouTube Music player as AX groups with DOM identifiers and class lists.
/// Query a specific player pane so playlist titles, descriptions and provider credits stay out of the text.
struct PearLyricsReader<Node> {
    let attribute: (Node, String) -> Any?

    private func children(_ node: Node) -> [Node] { attribute(node, kAXChildrenAttribute) as? [Node] ?? [] }
    private func role(_ node: Node) -> String? { attribute(node, kAXRoleAttribute) as? String }
    private func id(_ node: Node) -> String? { attribute(node, "AXDOMIdentifier") as? String }
    private func classes(_ node: Node) -> [String] { attribute(node, "AXDOMClassList") as? [String] ?? [] }

    private func find(in root: Node, depth: Int, limit: Int = 48, where matches: (Node) -> Bool) -> Node? {
        var level = [root]
        var visited = 0
        for distance in 0...depth {
            var next: [Node] = []
            for node in level {
                guard visited < limit else { return nil }
                visited += 1
                if matches(node) { return node }
                if distance < depth { next.append(contentsOf: children(node).prefix(max(0, limit - visited - next.count))) }
            }
            if next.isEmpty { break }
            level = next
        }
        return nil
    }

    func lyrics(in window: Node, for track: LyricsTrack) -> String? {
        guard let videoID = track.youtubeVideoID,
              let web = find(in: window, depth: 10, where: { role($0) == "AXWebArea" }),
              let layout = find(in: web, depth: 4, where: { id($0) == "layout" }),
              let page = children(layout).first(where: { id($0) == "player-page" }),
              let panel = children(page).first(where: { id($0) == "side-panel" }),
              matches(track, videoID: videoID, web: web, layout: layout),
              let tab = children(panel).first(where: { role($0) == "AXTabGroup" }),
              let lyricsTab = find(in: tab, depth: 4, where: { node in
                  guard ["AXRadioButton", "AXTab"].contains(role(node) ?? ""), classes(node).contains("tab-header") else { return false }
                  return [kAXTitleAttribute, kAXDescriptionAttribute].contains {
                      ["Lyrics", "가사"].contains(attribute(node, $0) as? String ?? "")
                  }
              }), selected(lyricsTab),
              let renderer = children(panel).first(where: { id($0) == "tab-renderer" }),
              let body = lyricBody(in: renderer),
              let text = originalText(in: body), selected(lyricsTab),
              matches(track, videoID: videoID, web: web, layout: layout) else { return nil }
        return text
    }

    private func selected(_ tab: Node) -> Bool {
        attribute(tab, kAXSelectedAttribute) as? Bool == true || attribute(tab, kAXValueAttribute) as? Int == 1
    }

    private func matches(_ track: LyricsTrack, videoID: String, web: Node, layout: Node) -> Bool {
        guard let url = attribute(web, kAXURLAttribute) as? URL, url.scheme == "https", url.host == "music.youtube.com" else { return false }
        if url.path == "/watch" {
            let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.filter { $0.name == "v" }
            return ids?.count == 1 && ids?.first?.value == videoID
        }
        guard let bar = children(layout).first(where: { role($0) == "AXToolbar" }),
              let title = children(bar).first(where: { role($0) == "AXHeading" && classes($0).contains("title") }),
              let subtitle = children(bar).first(where: { classes($0).contains("subtitle") }),
              let byline = children(subtitle).first(where: { classes($0).contains("byline") }),
              staticLabel(title) == track.title else { return false }
        // Album links share the byline. Only performer channel links establish an artist match.
        let artists = children(byline).compactMap { link -> String? in
            guard role(link) == "AXLink", let target = attribute(link, kAXURLAttribute) as? URL,
                  target.scheme == "https", target.host == "music.youtube.com",
                  target.path.hasPrefix("/channel/") else { return nil }
            return staticLabel(link)
        }
        return !artists.isEmpty && artists.joined(separator: ", ") == track.artist
    }

    private func staticLabel(_ node: Node) -> String? {
        guard let text = children(node).first(where: { role($0) == "AXStaticText" }) else { return nil }
        return attribute(text, kAXValueAttribute) as? String
    }

    private func lyricBody(in renderer: Node) -> Node? {
        // A message-renderer (e.g. "lyrics unavailable") can contain multiline static text too.
        var visited = 0
        func body(_ node: Node, depth: Int) -> Node? {
            guard visited < 48 else { return nil }
            visited += 1
            let names = classes(node)
            guard !names.contains("ytmusic-message-renderer"), role(node) != "AXLink" else { return nil }
            if names.contains("ytmusic-description-shelf-renderer"), names.contains("description") || id(node) == "description" {
                return node
            }
            guard depth > 0 else { return nil }
            for child in children(node).prefix(12) {
                if let match = body(child, depth: depth - 1) { return match }
            }
            return nil
        }
        return body(renderer, depth: 4)
    }

    private func originalText(in body: Node) -> String? {
        var parts: [String] = []
        var size = 0
        var visited = 0
        func collect(_ node: Node, depth: Int) -> Bool {
            visited += 1
            guard visited <= 200, depth <= 8 else { return false }
            let names = classes(node)
            if !Set(names).isDisjoint(with: ["source", "footer", "attribution", "ytmusic-message-renderer"]) { return true }
            switch role(node) {
            case "AXStaticText":
                if let text = attribute(node, kAXValueAttribute) as? String, !text.isEmpty {
                    size += text.utf8.count
                    guard size <= 65_536 else { return false }
                    parts.append(text)
                }
            case "AXGroup", "AXParagraph", "AXTextArea":
                for child in children(node) {
                    guard collect(child, depth: depth + 1) else { return false }
                }
            default:
                break
            }
            return true
        }
        guard collect(body, depth: 0) else { return nil }
        let lines = parts.joined(separator: "\n").replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard Set(lines.filter { !$0.isEmpty }).count >= 2 else { return nil }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
