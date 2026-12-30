import SwiftUI
import UniformTypeIdentifiers

struct FilesScreen: View {
  @Environment(Theater.self) private var theater
  @Environment(Transfers.self) private var transfers
  @Environment(Library.self) private var library
  @Bindable var intake: ImportCenter
  let active: Bool
  private var imports: Bool { intake.showImports }
  private var copying: Bool { intake.progress != nil }
  @State private var failure: Problem?
  @State private var cachedDownloads = [Download]()
  @State private var cachedImports = [Download]()
  private var visible: [Download] { imports ? cachedImports : cachedDownloads }

  var body: some View {
    VStack(spacing: 8) {
      Picker(t("Failai", "Files"), selection: $intake.showImports) {
        Text(t("Atsisiuntimai", "Downloads")).tag(false)
        Text(t("Importuoti", "Imported")).tag(true)
      }.pickerStyle(.segmented).controlSize(.small).padding(.horizontal)
        .transaction { $0.animation = nil }
      if let message = intake.progress {
        HStack(spacing: 10) {
          ProgressView()
          Text(message).lineLimit(2)
          Spacer(minLength: 0)
        }.font(.footnote).modifier(NoticeCard())
      } else if imports, let notice = intake.notice {
        HStack(alignment: .top) {
          Text(notice).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button(t("Uždaryti", "Close")) { intake.notice = nil }
        }.font(.footnote).modifier(NoticeCard())
      } else if !imports, let notice = transfers.notice {
        HStack(alignment: .top) {
          Text(notice).fixedSize(horizontal: false, vertical: true)
          Spacer()
          Button(t("Uždaryti", "Close")) { transfers.notice = nil }
        }.font(.footnote).modifier(NoticeCard())
      }
      if imports, !intake.pending.isEmpty {
        ForEach(intake.pending, id: \.self) { name in
          HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(name).lineLimit(1)
            Spacer()
            Text(t("Importuojama…", "Importing…")).font(.caption).foregroundStyle(.secondary)
          }.font(.footnote).padding(.horizontal)
        }
      }
      if let failure, !visible.isEmpty {
        HStack {
          Text(failure.reason).font(.footnote)
          Button(t("Uždaryti", "Close")) { self.failure = nil }
        }.padding(.horizontal)
      }
      if visible.isEmpty && copying { Spacer() } else if visible.isEmpty {
        ContentUnavailableView {
          Label(
            imports
              ? t("Importuotų failų nėra", "No imported videos")
              : t("Atsisiuntimų nėra", "No downloads"),
            systemImage: "folder")
        } description: {
          if imports {
            Text(t("Pasirinkite vaizdo įrašą ir paspauskite „Open“ („Atidaryti“).",
                   "Pick a video and tap Open."))
          }
        } actions: {
          if imports {
            Button {
              intake.pick(transfers: transfers)
            } label: {
              Label(t("Importuoti failą", "Import a file"), systemImage: "plus")
            }.buttonStyle(.glass)
          }
        }
      } else {
        List(visible) { file in
          FileRow(file: file)
            .swipeActions {
              Button(role: .destructive) {
                theater.cancel(file.key)
                do {
                  try transfers.delete(file, library: library)
                  if transfers.files.isEmpty {
                    intake.notice = nil
                    transfers.notice = nil
                    failure = nil
                  }
                } catch { failure = .file }
              } label: {
                Label(t("Ištrinti", "Delete"), systemImage: "trash.fill").labelStyle(.iconOnly)
              }.tint(.red).accessibilityLabel(t("Ištrinti", "Delete"))
            }
        }.listStyle(.plain)
      }
    }
    .onChange(of: transfers.files, initial: true) { _, files in
      cachedDownloads = files.filter { !$0.imported }
      cachedImports = files.filter { $0.imported }
    }
    .onChange(of: imports) { _, showing in
      intake.notice = nil
      transfers.notice = nil
      failure = nil
    }
    .navigationTitle(t("Failai", "Files")).navigationBarTitleDisplayMode(.inline)
    .successHaptic(count: transfers.files.filter(\.imported).count)
    .toolbar {
      if imports {
        Button {
          intake.pick(transfers: transfers)
        } label: { Label(t("Importuoti", "Import"), systemImage: "plus") }
      }
    }
  }
}

struct FilePoster: View {
  let key: PlayKey
  var body: some View {
    Artwork(work: key.work).frame(width: 58, height: 87)
      .clipShape(.rect(cornerRadius: 9)).accessibilityHidden(true)
  }
}

struct FileRow: View {
  @Environment(Library.self) private var library
  let file: Download
  @Environment(Transfers.self) private var transfers
  @Environment(Theater.self) private var theater
  var body: some View {
    Group {
      if let url = file.url, file.canPlay {
        Button {
          if theater.preparing(file.key) { theater.cancel(file.key); return }
          theater.open(
            Ticket(key: file.key, episode: nil, source: Stream(url: url)), library: library)
        } label: {
          HStack(spacing: 14) {
            FilePoster(key: file.key)
            VStack(alignment: .leading, spacing: 7) {
              title
              if let failure = theater.failure, failure.ticket.key.id == file.id {
                Text(failure.reason.reason).font(.footnote)
              } else if let progress = theater.progress(file.key) {
                Text(progress < 1 ? t("Skaitomas indeksas", "Indexing") + " · " + String(Int(progress*100)) + "%"
                    : t("Atveriamas vaizdas", "Opening video"))
                  .font(AppType.detail).monospacedDigit()
                ProgressView(value:progress).progressViewStyle(.linear)
              } else {
              Label(
                file.imported ? t("Importuota", "Imported") : t("Atsisiųsta", "Downloaded"),
                systemImage: "checkmark.circle"
              ).font(.caption)
              }
              if !file.detail.isEmpty {
                Text(file.detail).font(.caption).foregroundStyle(.secondary)
              }
            }
            Spacer()
            if theater.preparing(file.key) {
              Image(systemName:"xmark.circle.fill").font(.title2)
                .accessibilityLabel(t("Atšaukti","Cancel"))
            } else {
              Image(systemName: "play.circle.fill").font(.title2)
            }
          }.contentShape(Rectangle())
        }.buttonStyle(PressStyle())
      } else if file.url != nil {
        HStack(spacing: 14) {
          FilePoster(key: file.key)
          VStack(alignment: .leading, spacing: 7) {
            title
            Label(
              t("negalima groti", "can't play in the app"),
              systemImage: "exclamationmark.triangle"
            ).font(.caption)
            if !file.detail.isEmpty {
              Text(file.detail).font(.caption).foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        HStack(spacing: 14) {
          FilePoster(key: file.key)
          VStack(alignment: .leading, spacing: 7) {
            title
            FileStatus(file: file)
            if !file.detail.isEmpty {
              Text(file.detail).font(.caption).foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          controls
        }
      }
    }.padding(.vertical, 3)
  }
  private var title: some View {
    Text(file.key.title).font(AppType.action).multilineTextAlignment(.leading).lineLimit(2)
  }
  @ViewBuilder private var controls: some View {
    if file.issue != nil {
      Button {
        transfers.start(file.key)
      } label: {
        Label(t("Kartoti", "Retry"), systemImage: "arrow.clockwise.circle")
          .labelStyle(.iconOnly).font(.title2).frame(width: 50, height: 50)
      }.buttonStyle(.plain)
    } else if let paused = file.paused {
      Button {
        transfers.togglePause(file.id)
      } label: {
        Label(
          paused ? t("Tęsti", "Resume") : t("Pristabdyti", "Pause"),
          systemImage: paused ? "play.circle.fill" : "pause.circle.fill"
        )
        .labelStyle(.iconOnly).font(.title2).frame(width: 50, height: 50)
      }.buttonStyle(.plain)
    }
  }
}

struct FileStatus: View {
  let file: Download
  var body: some View {
    if let issue = file.issue {
      Label(issue.reason, systemImage: "exclamationmark.triangle").font(.footnote)
    } else {
      if let progress = file.progress { ProgressView(value: progress) }
      HStack(spacing: 6) {
        if file.paused == true {
          Text(t("Pristabdyta", "Paused"))
        } else if file.progress == nil {
          ProgressView().controlSize(.small)
          Text(t("Ruošiama", "Preparing"))
        }
        if let progress = file.progress {
          Text(progress.formatted(.percent.precision(.fractionLength(0))))
        }
      }.font(.caption.monospacedDigit())
    }
  }
}

struct NoticeCard: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(12)
      .background(.primary.opacity(0.065), in: .rect(cornerRadius: 14))
      .padding(.horizontal)
  }
}
