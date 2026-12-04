import SwiftUI

struct EmojiPicker: View {
    let pick: (String) -> Void
    private let emojis = "😀 😁 😂 🤣 😊 😍 😘 😜 🤔 😎 🥳 😴 😢 😭 😡 😱 🥰 😅 🙄 😇 👍 👎 👏 🙏 💪 👌 ✌️ 🤝 ❤️ 💔 🔥 🎉 🌹 🎂 ☕️ 🍜 ⭐️ ✅ ❓ 💯"
        .split(separator: " ").map(String.init)

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32)), count: 8), spacing: 4) {
            ForEach(emojis, id: \.self) { emoji in
                Button { pick(emoji) } label: { Text(emoji).font(.title2) }
                    .buttonStyle(.plain)
            }
        }
        .padding(10)
    }
}


struct StickerPicker: View {
    let pick: (String) -> Void
    private let stickers = "🐶 🐱 🐻 🐼 🐸 🐵 🦊 🐰 🥰 🤩 😭 🤯 🥱 🤗 🫡 🫶 🎉 🎁 🌈 🌻 🍀 🍕 🧋 🚀"
        .split(separator: " ").map(String.init)

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(56)), count: 6), spacing: 6) {
            ForEach(stickers, id: \.self) { sticker in
                Button { pick(sticker) } label: { Text(sticker).font(.system(size: 40)) }
                    .buttonStyle(.plain)
            }
        }
        .padding(12)
    }
}
