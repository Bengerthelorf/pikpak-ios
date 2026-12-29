import SwiftUI

/// The preview has only a small bitmap for folder.fill. Use a scalable
/// equivalent there, leaving native SF Symbols and rendering modes intact.
#if arch(wasm32)
struct FolderGlyph: View {
    var large: Bool

    var body: some View {
        let w: CGFloat = large ? 86 : 48
        let h = w * 0.76
        let r = w * 0.09
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: r).fill(Color(rgb: 0x2194e6))
                .frame(width: w * 0.46, height: h * 0.45)
            RoundedRectangle(cornerRadius: r).fill(Color(rgb: 0x2194e6))
                .frame(width: w, height: h * 0.87).offset(y: h * 0.13)
            RoundedRectangle(cornerRadius: r).fill(Color(rgb: 0xc1eaff))
                .frame(width: w, height: h * 0.76).offset(y: h * 0.21)
            RoundedRectangle(cornerRadius: r)
                .fill(LinearGradient(colors: [Color(rgb: 0x75d5ff), Color(rgb: 0x32a3f5)],
                                     startPoint: .top, endPoint: .bottom))
                .frame(width: w, height: h * 0.77).offset(y: h * 0.23)
        }
        .frame(width: w, height: h, alignment: .topLeading)
    }
}
#endif
