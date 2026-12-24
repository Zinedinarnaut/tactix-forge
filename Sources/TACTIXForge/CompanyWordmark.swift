import SwiftUI

struct CompanyWordmark: View {
    var body: some View {
        if let logo = NSImage(named: "TACTIXEngineering") {
            // The transparent canvas extends well beyond the lettering.
            Image(nsImage: logo)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 208, height: 32)
                .clipped()
                .accessibilityLabel(ProductIdentity.company)
        } else {
            Text(ProductIdentity.company).font(.callout)
        }
    }

    // The standard About panel embeds its credits as a static text attachment.
    static var credit: some View {
        CompanyWordmark()
            .foregroundStyle(.white)
            .padding(.vertical, 11)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 11))
    }

    static func showAboutPanel() {
        let renderer = ImageRenderer(content: credit)
        renderer.scale = 3
        guard let image = renderer.nsImage else {
            NSApp.orderFrontStandardAboutPanel(nil)
            return
        }
        image.accessibilityDescription = ProductIdentity.company
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(origin: .zero, size: image.size)
        let credits = NSMutableAttributedString(attachment: attachment)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        credits.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: credits.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
