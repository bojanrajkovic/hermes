import Foundation
import RepoKit

/// The text that shows beside a download's progress: "Downloading 12 of 65 MB", "Downloading
/// 12 MB" when GitHub doesn't send the archive's size, and then "Unpacking".
func archiveProgressLabel(_ progress: ArchiveProgress) -> String {
    switch progress {
    case .downloading(let bytes, let total?): "Downloading \(megabytes(bytes, of: total)) of \(megabytes(total, of: total)) MB"
    case .downloading(0, nil): "Downloading"
    case .downloading(let bytes, nil): "Downloading \(megabytes(bytes, of: bytes)) MB"
    case .unpacking: "Unpacking"
    }
}

/// The part of a download or an unpack that is done, from 0 to 1. Nil when GitHub doesn't send
/// the archive's size, so nobody knows how much of the download is left.
func archiveProgressFraction(_ progress: ArchiveProgress) -> Double? {
    switch progress {
    case .downloading(let bytes, let total?): min(Double(bytes) / Double(max(total, 1)), 1)
    case .downloading(_, nil): nil
    case .unpacking(let files, let total): min(Double(files) / Double(max(total, 1)), 1)
    }
}

/// Formats a byte count in megabytes. It keeps one decimal when `largest`, the largest count
/// shown beside it, is under 10 MB, so a small archive doesn't read "0 of 3 MB".
private func megabytes(_ bytes: Int64, of largest: Int64) -> String {
    (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(largest < 10_000_000 ? 1 : 0)))
}

#if os(iOS)
import HermesUI
import SwiftUI

/// A thin bar under the title of the file list and of the diff, which shows the progress of
/// the repository's download. Until the download finishes, Go to Definition searches only the
/// lines that the diff shows.
///
/// The bar shows while the archive downloads and unpacks. After a failure it shows one line
/// of text and no bar. It shows nothing when the app has the archive, and nothing while the
/// app waits for a network that allows the download.
private struct ArchiveProgressBar: View {
    let files: ChangedFiles

    var body: some View {
        switch files.archive {
        case .inProgress(let progress):
            strip(ArchiveProgressLine(progress: progress))
        case .failed:
            strip(
                Text("The repository didn't download. Go to Definition searches only this pull request's diff.")
                    .font(Theme.Fonts.pageMeta)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            )
        case .waiting, .ready:
            EmptyView()
        }
    }

    private func strip(_ content: some View) -> some View {
        content
            .padding(.horizontal, Theme.detailInset)
            .padding(.vertical, Theme.editorInset)
            .background(.bar)
    }
}

extension View {
    /// Shows the progress bar of the repository's download above this view, under the title.
    ///
    /// The bar is stacked above the view instead of added with `safeAreaInset`, because the
    /// diff's collection view doesn't inset its rows for a SwiftUI safe area inset.
    public func archiveProgress(of files: ChangedFiles) -> some View {
        VStack(spacing: 0) {
            ArchiveProgressBar(files: files)
            self
        }
    }
}

/// A download's progress as a label above a thin bar.
struct ArchiveProgressLine: View {
    let progress: ArchiveProgress

    var body: some View {
        let fraction = archiveProgressFraction(progress)
        ProgressView(value: fraction) {
            HStack(spacing: Theme.rowGlyphSpacing) {
                Text(verbatim: archiveProgressLabel(progress))
                    .font(Theme.Fonts.pageMeta)
                    .foregroundStyle(.secondary)
                // Without a fraction the bar stays empty, so a spinner shows that the download is running.
                if fraction == nil { ProgressView().controlSize(.mini) }
            }
        }
        .progressViewStyle(.linear)
    }
}
#endif
