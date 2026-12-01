import UIKit

enum MemoMarkdownRenderer {
    private static let inlineOptions = AttributedString.MarkdownParsingOptions(
        interpretedSyntax: .inlineOnlyPreservingWhitespace
    )

    private static let verbatimSpans: NSRegularExpression? = {
        // Match code first so a link written inside backticks is rendered as code.
        let code = #"(`+)(?!`).*?(?<!`)\1(?!`)"#
        let label = #"(?:\\.|[^\[\]\\]|\[(?:\\.|[^\[\]\\])*\])*"#
        let destination = #"(?:\\.|[^()\\]|\((?:\\.|[^()\\])*\))*"#
        let linkOrImage = #"(?<!\\)!?\["# + label + #"\]\("# + destination + #"\)"#
        let autolink = #"<(?:[a-zA-Z][a-zA-Z0-9+.-]*:|[^<>\s@]+@)[^<>\s]+>"#
        let strike = #"(?<!\\)~~(?=\S).*?(?<=\S)~~"#
        return try? NSRegularExpression(
            pattern: [code, linkOrImage, autolink, strike].joined(separator: "|"),
            options: .dotMatchesLineSeparators
        )
    }()

    static func render(_ source: String, traits: UITraitCollection) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        let bodyFont = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits)
        let headingFont = UIFontMetrics(forTextStyle: .headline)
            .scaledFont(for: .systemFont(ofSize: 20, weight: .semibold), compatibleWith: traits)
        var listLevels: [ListLevel] = []
        var openFence: Substring?
        var plainLines: [String] = []
        let plainAttributes: [NSAttributedString.Key: Any] = [.font: bodyFont, .foregroundColor: UIColor.tkPrimaryText]

        func flushPlainParagraph(followedByLine: Bool) {
            guard !plainLines.isEmpty else { return }
            appendInline(plainLines.joined(separator: "\n"), font: bodyFont, attributes: plainAttributes, to: output)
            if followedByLine { output.append(NSAttributedString(string: "\n", attributes: plainAttributes)) }
            plainLines.removeAll(keepingCapacity: true)
        }

        var nextLine = 0

        func appendContinuations(to firstLine: String, matching continuation: (String) -> String?) -> String {
            var content = [firstLine]
            while nextLine < lines.count, let line = continuation(lines[nextLine]) {
                content.append(line)
                nextLine += 1
            }
            return content.joined(separator: " ")
        }

        func paragraphContinuation(_ line: String) -> String? {
            let text = line.drop(while: \.isWhitespace)
            guard !text.isEmpty, text.first != ">",
                  listMarker(in: text) == nil, headingBody(in: text) == nil,
                  !text.hasPrefix("```"), !text.hasPrefix("~~~") else { return nil }
            return String(text)
        }

        func quoteBody(_ line: Substring) -> String? {
            let indent = line.prefix { $0 == " " }.count
            let content = line.dropFirst(min(indent, 3))
            guard content.first == ">" else { return nil }
            return String(content.dropFirst().drop(while: { $0.isWhitespace }))
        }

        while nextLine < lines.count {
            let line = lines[nextLine]
            nextLine += 1
            let indentation = line.prefix { $0 == " " }.count
            let block = indentation < 4 ? line.dropFirst(indentation) : line[...]
            let fence = block.prefix { $0 == block.first && ($0 == "`" || $0 == "~") }
            let afterFence = block.dropFirst(fence.count)
            let opensFence = fence.count >= 3 && (fence.first != "`" || !afterFence.contains("`"))
            if openFence != nil || opensFence {
                flushPlainParagraph(followedByLine: true)
                output.append(NSAttributedString(
                    string: line + (nextLine < lines.count ? "\n" : ""), attributes: plainAttributes
                ))
                listLevels.removeAll()
                if let opened = openFence {
                    if fence.hasPrefix(opened) && afterFence.allSatisfy(\.isWhitespace) { openFence = nil }
                } else {
                    openFence = fence
                }
                continue
            }
            let isBlank = line.allSatisfy(\.isWhitespace)
            let blockText: String
            let marker: String
            let font: UIFont
            var firstLineIndent: CGFloat = 0

            let allowsList = indentation < 4 || listLevels.contains {
                indentation >= $0.indentation && indentation < $0.contentIndentation + 4
            }
            if allowsList, let item = listMarker(in: line.dropFirst(indentation)) {
                while let previous = listLevels.last, previous.indentation > indentation {
                    listLevels.removeLast()
                }
                let contentIndentation = indentation + item.sourceWidth
                if listLevels.last.map({ indentation >= $0.contentIndentation }) ?? true {
                    listLevels.append(ListLevel(indentation: indentation, contentIndentation: contentIndentation))
                }

                let depth = listLevels.count - 1
                listLevels[depth].contentIndentation = contentIndentation
                firstLineIndent = CGFloat(depth) * bodyFont.pointSize
                if let number = item.number {
                    let numbering = listLevels[depth].numbering
                    let displayNumber = numbering?.separator == item.separator ? numbering?.nextNumber ?? number : number
                    listLevels[depth].numbering = (item.separator, displayNumber + 1)
                    marker = "\(displayNumber). "
                } else {
                    listLevels[depth].numbering = nil
                    marker = "• "
                }
                blockText = appendContinuations(to: item.body, matching: paragraphContinuation)
                font = bodyFont
            } else {
                if !isBlank { listLevels.removeAll() }
                if let heading = headingBody(in: block) {
                    let content = heading.trimmingCharacters(in: .whitespaces)
                    blockText = content.replacingOccurrences(of: #"\s+#+$"#, with: "", options: .regularExpression)
                    marker = ""
                    font = headingFont
                } else if let quote = quoteBody(line[...]) {
                    if quote.isEmpty {
                        blockText = ""
                        marker = ""
                    } else {
                        blockText = appendContinuations(to: quote) { line in
                            if let text = quoteBody(line[...]) {
                                return text.isEmpty ? nil : text
                            }
                            return paragraphContinuation(line)
                        }
                        marker = "▎ "
                    }
                    font = bodyFont
                } else if !isBlank {
                    plainLines.append(line)
                    continue
                } else {
                    blockText = line
                    marker = ""
                    font = bodyFont
                }
            }

            flushPlainParagraph(followedByLine: true)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            paragraph.firstLineHeadIndent = firstLineIndent
            paragraph.headIndent = firstLineIndent + (marker as NSString).size(withAttributes: [.font: font]).width
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: UIColor.tkPrimaryText,
                .paragraphStyle: paragraph
            ]
            output.append(NSAttributedString(string: marker, attributes: attributes))
            appendInline(blockText, font: font, attributes: attributes, to: output)
            if nextLine < lines.count {
                output.append(NSAttributedString(string: "\n", attributes: attributes))
            }
        }
        flushPlainParagraph(followedByLine: false)
        return output
    }

    private struct ListLevel {
        let indentation: Int
        var contentIndentation: Int
        var numbering: (separator: Swift.Character, nextNumber: Int)?
    }

    private struct ListMarker {
        let number: Int?
        let separator: Swift.Character
        let body: String
        let sourceWidth: Int
    }

    private static func listMarker(in block: Substring) -> ListMarker? {
        let digits = block.prefix { ("0"..."9").contains($0) }
        let suffix = block.dropFirst(digits.count)
        let afterMarker = suffix.dropFirst()
        guard let separator = suffix.first, afterMarker.first?.isWhitespace == true else { return nil }

        let number = Int(digits)
        if digits.isEmpty {
            guard "-+*".contains(separator) else { return nil }
        } else {
            guard (1...9).contains(digits.count), number != nil, ".)".contains(separator) else { return nil }
        }

        let body = afterMarker.drop(while: \.isWhitespace)
        return ListMarker(number: number, separator: separator, body: String(body), sourceWidth: block.count - body.count)
    }

    private static func headingBody(in block: Substring) -> Substring? {
        let marks = block.prefix { $0 == "#" }
        let body = block.dropFirst(marks.count)
        guard (1...6).contains(marks.count), body.first?.isWhitespace == true else { return nil }
        return body
    }

    private static func appendInline(
        _ source: String,
        font: UIFont,
        attributes: [NSAttributedString.Key: Any],
        to output: NSMutableAttributedString
    ) {
        let text = source as NSString
        let spans = verbatimSpans?.matches(in: source, range: NSRange(location: 0, length: text.length)) ?? []
        let literals = spans.filter { $0.range(at: 1).location == NSNotFound }
            .map { (range: $0.range, text: text.substring(with: $0.range)) }

        // Opaque text lets emphasis enclose a literal span without interpreting its contents.
        let marker = "\u{F0000}"
        var token = marker
        while source.contains(token) { token += marker }
        let maskedSource = NSMutableString(string: source)
        for literal in literals.reversed() {
            maskedSource.replaceCharacters(in: literal.range, with: token)
        }

        let masked = maskedSource as String
        let mayContainExplicitLink = masked.contains("[") || masked.contains("<")
        guard let formatted = try? AttributedString(markdown: masked, options: inlineOptions),
              !formatted.runs.contains(where: { run in
                  run.imageURL != nil || (mayContainExplicitLink && run.link != nil) ||
                      run.inlinePresentationIntent?.contains(.strikethrough) == true
              }) else {
            // Keep the source visible when Foundation consumes unsupported Markdown syntax.
            output.append(NSAttributedString(string: source, attributes: attributes))
            return
        }

        var restored = literals.makeIterator()
        for run in formatted.runs {
            var runAttributes = attributes
            let intent = run.inlinePresentationIntent ?? []
            let isCode = intent.contains(.code)
            let baseFont = isCode ? UIFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular) : font
            var fontTraits = baseFont.fontDescriptor.symbolicTraits
            if intent.contains(.stronglyEmphasized) { fontTraits.insert(.traitBold) }
            if intent.contains(.emphasized) { fontTraits.insert(.traitItalic) }
            if fontTraits != baseFont.fontDescriptor.symbolicTraits,
               let descriptor = baseFont.fontDescriptor.withSymbolicTraits(fontTraits) {
                runAttributes[.font] = UIFont(descriptor: descriptor, size: baseFont.pointSize)
            } else {
                runAttributes[.font] = baseFont
            }
            if isCode { runAttributes[.backgroundColor] = UIColor.tkMutedSurface }
            let pieces = String(formatted.characters[run.range]).components(separatedBy: token)
            for (index, piece) in pieces.enumerated() {
                if index > 0, let literal = restored.next() {
                    output.append(NSAttributedString(string: literal.text, attributes: runAttributes))
                }
                output.append(NSAttributedString(string: piece, attributes: runAttributes))
            }
        }
    }
}
