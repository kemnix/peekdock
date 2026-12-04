import SwiftUI
import UniformTypeIdentifiers
import os.log

private let logger = Logger(subsystem: "dev.kemnix.peekdock", category: "ReviewView")

struct ReviewView: View {
    @Environment(LocalizationManager.self) private var l10n
    @Bindable var session: ReviewSession
    let onSave: (ReviewExportOptions) -> Void
    let onCancel: () -> Void

    @State private var isShowingDirectoryPicker = false
    @FocusState private var isListFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                slideList
                    .frame(minWidth: 180, maxWidth: 260)

                ReviewPreview(session: session)
            }
            .frame(minWidth: 800, minHeight: 500)
            .disabled(session.isExporting)

            Divider()

            exportOptions
                .frame(minHeight: 100)
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear {
            isListFocused = true
        }
    }

    // MARK: - Slide list

    private var slideList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(l10n.t("review.slides"))
                    .font(.headline)
                    .foregroundStyle(.white)

                Spacer()

                Text(l10n.t("review.selectedCount", session.selectedSlides.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()
                .background(Color.gray.opacity(0.2))

            ScrollViewReader { proxy in
                // Clicking a row only changes the preview (List selection). Inclusion in the
                // export is toggled with the checkbox or the Space key. Rows can be dragged to reorder.
                List(selection: $session.selectedID) {
                    ForEach(Array(session.slides.enumerated()), id: \.element.id) { index, slide in
                        SlideThumbnailRow(
                            slide: slide,
                            index: index,
                            images: session.images,
                            onToggle: { session.toggleSelection(id: slide.id) }
                        )
                        .listRowInsets(EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4))
                    }
                    .onMove { source, destination in
                        session.moveSlide(from: source, to: destination)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .focused($isListFocused)
                .onKeyPress(.space) {
                    session.toggleSelectedSlideInclusion()
                    return .handled
                }
                .onChange(of: session.selectedID) { _, newID in
                    // Keeps the row visible when the selection changes via the window-level key fallback.
                    guard let newID else { return }
                    proxy.scrollTo(newID)
                }
            }
        }
        .background(Color.black)
    }

    // MARK: - Export options

    private var exportOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let message = session.exportErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(l10n.t("review.export.failed", message))
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
                .font(.callout)
                .foregroundStyle(.red)
            }

            HStack(alignment: .bottom, spacing: 32) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(l10n.t("review.exportFormat"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))

                    Picker("", selection: $session.exportFormat) {
                        Text(l10n.t("review.format.separatePngs")).tag(ExportFormat.separatePngs)
                        Text(l10n.t("review.format.combinedPdf")).tag(ExportFormat.combinedPdf)
                    }
                    .pickerStyle(.menu)
                    .tint(Color.accentColor)
                    .frame(width: 180)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(l10n.t("review.saveLocation"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))

                    HStack(spacing: 10) {
                        Text(session.destinationDirectory?.lastPathComponent ?? l10n.t("review.selectFolder"))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 240, alignment: .leading)
                            .font(.system(size: 12))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color(NSColor.textBackgroundColor).opacity(0.15))
                            .overlay(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .stroke(Color.white.opacity(0.35), lineWidth: 1)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            .help(session.destinationDirectory?.path ?? "")

                        Button(l10n.t("button.choose")) {
                            isShowingDirectoryPicker = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.regular)
                    }
                }

                Spacer()

                HStack(spacing: 16) {
                    if session.isExporting {
                        ProgressView()
                            .controlSize(.small)
                        Text(l10n.t("review.exporting"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Button(l10n.t("button.cancel"), action: onCancel)
                        .buttonStyle(.bordered)
                        .foregroundStyle(.white.opacity(0.6))
                        .controlSize(.regular)

                    Button(l10n.t("button.save")) {
                        guard let destination = session.destinationDirectory else { return }
                        onSave(ReviewExportOptions(
                            slides: session.selectedSlides,
                            format: session.exportFormat,
                            destination: destination
                        ))
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                    .opacity(canSave ? 1.0 : 0.5)
                    .controlSize(.regular)
                }
            }
            .disabled(session.isExporting)
        }
        .fileImporter(
            isPresented: $isShowingDirectoryPicker,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    session.setDestination(url)
                }
            case .failure(let error):
                logger.error("Directory selection failed: \(error.localizedDescription)")
            }
        }
    }

    private var canSave: Bool {
        !session.isExporting && !session.selectedSlides.isEmpty && session.destinationDirectory != nil
    }
}

// MARK: - Preview

/// Shows the selected slide at full resolution. Only this one full-size image is kept in memory;
/// the cached thumbnail is shown while it loads.
private struct ReviewPreview: View {
    @Environment(LocalizationManager.self) private var l10n
    let session: ReviewSession

    @State private var image: NSImage?

    var body: some View {
        let slide = session.selectedSlide
        ZStack {
            if let slide {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .padding(8)
                } else {
                    ProgressView()
                }
                Color.clear
                    .task(id: slide.id) {
                        image = session.images.cachedThumbnail(for: slide.originalPath)
                        let full = await session.images.fullImage(for: slide.originalPath)
                        guard !Task.isCancelled else { return }
                        image = full
                    }
            } else {
                Text(session.slides.isEmpty ? l10n.t("review.empty") : l10n.t("review.selectToPreview"))
                    .font(.title2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.6))
    }
}

// MARK: - Row

struct SlideThumbnailRow: View {
    @Environment(LocalizationManager.self) private var l10n
    let slide: SlideItem
    let index: Int
    let images: ReviewImageCache
    let onToggle: () -> Void

    @State private var thumbnail: NSImage?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggle) {
                Image(systemName: slide.isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15))
                    .foregroundStyle(slide.isSelected ? Color.accentColor : .secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(l10n.t("review.spaceToToggle"))
            .accessibilityLabel(l10n.t("review.includeInExport"))
            .accessibilityAddTraits(slide.isSelected ? .isSelected : [])

            Group {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(width: 80, height: 45)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .opacity(slide.isSelected ? 1.0 : 0.4)

            Text("\(index + 1)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(slide.isSelected ? 1.0 : 0.5))
                .frame(width: 24)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .task(id: slide.originalPath) {
            if let cached = images.cachedThumbnail(for: slide.originalPath) {
                thumbnail = cached
                return
            }
            thumbnail = await images.thumbnail(for: slide.originalPath)
        }
    }
}
