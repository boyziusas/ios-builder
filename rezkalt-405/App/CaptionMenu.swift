import SwiftUI
import AVKit
import UniformTypeIdentifiers

enum CaptionFocus { case audio, subtitles }

struct CaptionMenu: View {
    let movie:Playback
    var focus: CaptionFocus = .subtitles
    @Environment(\.dismiss) private var dismiss
    @State private var pending:String?

    var onClose: () -> Void = {}
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:0) {
                HStack(spacing:10) {
                    if let poster = movie.coverImage {
                        Image(uiImage:poster).resizable().interpolation(.high).scaledToFill()
                            .frame(width:30,height:44).clipShape(.rect(cornerRadius:5)).accessibilityHidden(true)
                    }
                    VStack(alignment:.leading,spacing:2) {
                        Text(focus == .audio ? t("Garsas","Audio") : t("Subtitrai","Subtitles"))
                            .font(.headline)
                        Text(movie.playbackTitle).lineLimit(1).font(.caption).foregroundStyle(.secondary)
                    }
                }.frame(minHeight:56)
                Divider()
                if focus == .audio {
                    if movie.voiceLabels.isEmpty {
                        Text(t("Garso takelių nerasta","No audio tracks")).foregroundStyle(.secondary).padding(.vertical,12)
                    }
                    ForEach(movie.voiceLabels.indices,id:\.self) { index in
                        Button {
                            movie.chooseVoice(index)
                            dismiss()
                        } label: { option(movie.voiceLabels[index],movie.chosenVoice == index) }
                    }
                } else {
                    Button { movie.off(); dismiss() } label: { option(t("Išjungti","Off"),movie.captionsOff) }
                    if let group = movie.legible {
                        ForEach(movie.selectableIndices(group),id:\.self) { index in
                            let track = group.options[index]
                            let label = track.displayName + (movie.generated(track) ? t(" · Transkripcija"," · Transcribed") : "")
                            Button { movie.chooseNative(index); dismiss() } label: { option(label,movie.embeddedChoice == index) }
                        }
                    }
                    ForEach(movie.available) { track in
                        Button { load(track) } label: { option(track.name,movie.chosen == track.name) }
                    }
                    Divider()
                    Button { pickCaption() } label: {
                        Label(t("Importuoti SRT arba VTT","Import SRT or VTT"),systemImage:"folder")
                            .frame(maxWidth:.infinity,minHeight:46,alignment:.leading).contentShape(Rectangle())
                    }
                    if pending != nil { ProgressView() }
                    if movie.note == .captions { Text(Problem.captions.reason).font(.footnote).foregroundStyle(.secondary) }
                }
            }.font(.callout).padding(.horizontal,18).padding(.bottom,8)
        }
        .buttonStyle(.plain)
        .preferredColorScheme(.dark)
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of:movie.note) { _, value in if value == .captions { pending = nil } }
        .onChange(of:movie.selectionReady) { _, value in if pending != nil && value == movie.selection { dismiss() } }
        .onDisappear(perform:onClose)
    }
    private func pickCaption() {
        let types = ["srt","vtt"].compactMap { UTType(filenameExtension:$0) }
        FilePicker.shared.present(types:types,multiple:false) { urls in
            if let url = urls.first { load(Caption(name:url.lastPathComponent,url:url)) }
        }
    }
    private func load(_ track:Caption) {
        movie.note = nil
        pending = track.name
        movie.loadCaption(track,explicitAirPlay:true)
    }
    private func option(_ title:String,_ selected:Bool) -> some View {
        HStack {
            Text(title)
            Spacer()
            if selected { Image(systemName:"checkmark") }
        }.frame(minHeight:46).contentShape(Rectangle())
    }
}
