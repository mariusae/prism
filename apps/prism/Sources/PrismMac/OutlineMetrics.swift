import AppKit

struct OutlineMetrics {
    var typography: Typography

    init(typography: Typography) {
        self.typography = typography
    }


    var fontSize: CGFloat { typography.size }
    /// How far each level of the outline is indented.
    var indent: CGFloat { round(fontSize * typography.indent) }
    var body: NSFont { Typography.font(typography.bodyFamily, face: typography.bodyFace, size: fontSize) }
    var code: NSFont {
        Typography.font(typography.monospaceFamily, face: typography.monospaceFace, size: round(fontSize * 0.88), monospaced: true)
    }
    var lineHeightMultiple: CGFloat { typography.lineHeight }
    /// The space after each row.
    var rowSpacing: CGFloat { round(fontSize * typography.rowSpacing) }
    var columnWidth: CGFloat { typography.lineLength }

    func heading(_ level: Int) -> NSFont {
        switch typography.headingCase {
        case .family:
            break
        case .bold:
            // At the text's size: bold says it is a heading.
            return typography.headingFont(size: fontSize, weight: .bold)
        case .smallCaps where typography.headingHasSmallCaps:
            // The face's own small capitals, its capitals small too.
            let font = typography.headingFont(size: round(fontSize * (level == 1 ? 1.08 : 1)), weight: .bold)
            let features: [[NSFontDescriptor.FeatureKey: Int]] = [
                [.typeIdentifier: kLowerCaseType, .selectorIdentifier: kLowerCaseSmallCapsSelector],
                [.typeIdentifier: kUpperCaseType, .selectorIdentifier: kUpperCaseSmallCapsSelector],
            ]
            return Typography.withFeatures(font, adding: features)
        case .smallCaps, .caps:
            // Capitals, set small: as tall as the text's small letters, near enough.
            return typography.headingFont(size: round(fontSize * HeadingCase.capitalsScale(level: level)), weight: .bold)
        }
        // The first level at the scale set; the rest step down to body size.
        let scale = typography.headingScale
        let (factor, weight): (CGFloat, NSFont.Weight) = switch level {
        case 1: (scale, .bold)
        case 2: (1 + (scale - 1) / 2, .bold)
        case 3: (1 + (scale - 1) / 5, .semibold)
        default: (1, .semibold)
        }
        return typography.headingFont(size: round(fontSize * factor), weight: weight)
    }
}

