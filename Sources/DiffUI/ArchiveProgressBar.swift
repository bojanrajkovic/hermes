import Foundation
import RepoKit

/// Returns the label for a download's progress: "Downloading 12 of 65 MB", or "Downloading
/// 12 MB" when GitHub doesn't send the archive's size, and then "Unpacking".
func archiveProgressLabel(_ progress: ArchiveProgress) -> String {
    switch progress {
    case .downloading(let bytes, let total?): "Downloading \(megabytes(bytes, of: total)) of \(megabytes(total, of: total)) MB"
    case .downloading(0, nil): "Downloading"
    case .downloading(let bytes, nil): "Downloading \(megabytes(bytes, of: bytes)) MB"
    case .unpacking: "Unpacking"
    }
}

/// Returns the fraction of a download or an unpack that is done, from 0 to 1. Returns nil for a
/// download when GitHub doesn't send the archive's size.
func archiveProgressFraction(_ progress: ArchiveProgress) -> Double? {
    switch progress {
    case .downloading(let bytes, let total?): min(Double(bytes) / Double(max(total, 1)), 1)
    case .downloading(_, nil): nil
    case .unpacking(let files, let total): min(Double(files) / Double(max(total, 1)), 1)
    }
}

/// Formats a byte count in megabytes. `largest` is the largest count in the same label. When
/// `largest` is under 10 MB, the result has one decimal place, because whole megabytes would
/// show a small archive as "0 of 3 MB".
private func megabytes(_ bytes: Int64, of largest: Int64) -> String {
    (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(largest < 10_000_000 ? 1 : 0)))
}

#if os(iOS)
import HermesUI
import SwiftUI

/// A thin bar that shows the progress of the repository's download, under the title of the
/// file list and of the diff. Until the download finishes, Go to Definition searches only the
/// pull request's changed files.
///
/// The view shows the bar while the archive downloads and unpacks. After a failure it shows one
/// line of text in place of the bar. The view is empty when the app has the archive, and while
/// the app waits for a network that allows the download.
private struct ArchiveProgressBar: View {
    let files: ChangedFiles

    var body: some View {
        switch files.archive {
        case .inProgress(let progress):
            strip(ArchiveProgressLine(progress: progress))
        case .failed:
            strip(
                Text("The repository didn't download. Go to Definition searches only this pull request's changed files.")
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
    /// The modifier stacks the bar above the view instead of adding it with `safeAreaInset`,
    /// because the diff's collection view doesn't inset its rows for a SwiftUI safe area inset.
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
