import Foundation

public enum ConversionStatus: String, Sendable {
    case pending
    case converting
    case completed
    case verified
    case skipped
    case failed

    package var isReadyForConversion: Bool {
        switch self {
        case .pending, .skipped, .failed:
            return true
        case .converting, .completed, .verified:
            return false
        }
    }
}

package enum WindowMetrics {
    package static let defaultWidth: CGFloat = 980
    package static let defaultHeight: CGFloat = 680
    package static let minimumWidth: CGFloat = 760
    package static let minimumHeight: CGFloat = 520
}

package enum LocalizationKey: String, CaseIterable {
    case lutEnabled = "lut.enabled"
    case lutSelect = "lut.select"
    case lutManage = "lut.manage"
    case lutSearch = "lut.search"
    case lutEmpty = "lut.empty"
    case lutHint = "lut.hint"
    case lutImportFiles = "lut.importFiles"
    case lutImportFolder = "lut.importFolder"
    case lutDelete = "lut.delete"
    case lutDone = "lut.done"
    case lutInvalid = "lut.invalid"
    case lutUnsupported = "lut.unsupported"
    case lutRenderError = "lut.renderError"
    case lutNotApplicable = "lut.notApplicable"
    case lutImportSummary = "lut.importSummary"

    case appTitle = "app.title"
    case appSubtitle = "app.subtitle"

    case tabConvert = "tab.convert"
    case tabMedia = "tab.media"

    case toolbarAdd = "toolbar.add"
    case toolbarFailedOnly = "toolbar.failedOnly"
    case subtitleFiles = "subtitle.files"
    case subtitleFailed = "subtitle.failed"

    case tableName = "table.name"
    case tableSource = "table.source"
    case tableOutput = "table.output"
    case tableStatus = "table.status"
    case tableSize = "table.size"

    case dropZoneHint = "dropZone.hint"
    case dropZoneSelectFiles = "dropZone.selectFiles"
    case dropZoneSelectFolder = "dropZone.selectFolder"

    case fileListClear = "fileList.clear"
    case fileListRemove = "fileList.remove"
    case fileListScanning = "fileList.scanning"
    case fileListOverwrite = "fileList.overwrite"
    case fileListOverwriteHelp = "fileList.overwriteHelp"
    case fileListCopyChecksum = "fileList.copyChecksum"

    case statusPending = "status.pending"
    case statusConverting = "status.converting"
    case statusDone = "status.done"
    case statusVerified = "status.verified"
    case statusSkipped = "status.skipped"
    case statusAlreadyVerified = "status.alreadyVerified"
    case statusError = "status.error"

    case outputLabel = "output.label"
    case outputPlaceholder = "output.placeholder"
    case outputSelect = "output.select"
    case outputSkipExisting = "output.skipExisting"
    case outputVerifyAfterConversion = "output.verifyAfterConversion"
    case outputDeleteOriginalAfterConversion = "output.deleteOriginalAfterConversion"
    case outputVerifyRequiredForDelete = "output.verifyRequiredForDelete"
    case outputSpace = "output.space"
    case outputLayoutTitle = "output.layout"
    case layoutPreserveStructure = "layout.preserveStructure"
    case layoutFlat = "layout.flat"
    case layoutByCard = "layout.byCard"
    case layoutByDate = "layout.byDate"
    case optionsTitle = "options.title"
    case optionsDeleteWarning = "options.deleteWarning"

    case backupTitle = "backup.title"
    case backupChoose = "backup.choose"
    case backupRemove = "backup.remove"
    case backupLabel = "backup.label"
    case backupHint = "backup.hint"
    case backupMissing = "backup.missing"
    case backupSameVolume = "backup.sameVolume"
    case backupSameVolumeShort = "backup.sameVolumeShort"

    case actionStart = "action.start"
    case actionCancel = "action.cancel"
    case actionRevealInFinder = "action.revealInFinder"

    case summaryFinished = "summary.finished"
    case summaryCancelled = "summary.cancelled"
    case summaryConverted = "summary.converted"
    case summarySkipped = "summary.skipped"
    case summaryFailed = "summary.failed"
    case summaryDuration = "summary.duration"

    case cardDetected = "card.detected"
    case cardSummary = "card.summary"
    case cardAdded = "card.added"
    case cardEject = "card.eject"
    case cardDismiss = "card.dismiss"
    case cardPrompt = "card.prompt"
    case cardEjectFailed = "card.ejectFailed"

    case confirmDeleteTitle = "confirmDelete.title"
    case confirmDeleteMessage = "confirmDelete.message"
    case confirmDeleteAction = "confirmDelete.action"

    case quitTitle = "quit.title"
    case quitMessage = "quit.message"
    case quitConfirm = "quit.confirm"
    case quitContinue = "quit.continue"

    case progressFormat = "progress.format"
    case progressCopying = "progress.copying"
    case progressVerifying = "progress.verifying"
    case progressBackingUp = "progress.backingUp"
    case progressVerifyingBackup = "progress.verifyingBackup"
    case progressSpeed = "progress.speed"
    case progressRemaining = "progress.remaining"
    case storageUnavailable = "storage.unavailable"
    case storageInsufficient = "storage.insufficient"
    case manifestWritten = "manifest.written"
    case manifestFailed = "manifest.failed"

    case errorSourceNotFound = "error.sourceNotFound"
    case errorOutputNotWritable = "error.outputNotWritable"
    case errorOutputExists = "error.outputExists"
    case errorOutputConflict = "error.outputConflict"
    case errorVerificationFailed = "error.verificationFailed"
    case errorContentMismatch = "error.contentMismatch"
    case errorDeleteOriginalFailed = "error.deleteOriginalFailed"
    case errorDiscardExistingFailed = "error.discardExistingFailed"
    case errorCopyFailed = "error.copyFailed"
    case errorBackup = "error.backup"

    case notificationTitle = "notification.title"
    case notificationBody = "notification.body"

    case updateCheck = "update.check"
    case updateReady = "update.ready"
    case updateReadyDetail = "update.readyDetail"
    case updatePasswordDetail = "update.passwordDetail"
    case updateRestart = "update.restart"
    case updateLater = "update.later"
    case updateReadyMessage = "update.readyMessage"
    case updateReadyPasswordMessage = "update.readyPasswordMessage"
    case updateUpToDateTitle = "update.upToDateTitle"
    case updateUpToDateMessage = "update.upToDateMessage"
    case updateFailedTitle = "update.failedTitle"
    case updateMoveToApplications = "update.moveToApplications"
    case updateInvalidSignature = "update.invalidSignature"
    case updateInvalidArchive = "update.invalidArchive"
    case updateInstallFailed = "update.installFailed"

    case mediaFolderPlaceholder = "media.folderPlaceholder"
    case mediaSelectFolder = "media.selectFolder"
    case mediaRefresh = "media.refresh"
    case mediaCount = "media.count"
    case mediaEmpty = "media.empty"
    case mediaNoSelection = "media.noSelection"
    case mediaPrevious = "media.previous"
    case mediaNext = "media.next"
    case mediaAddSelected = "media.addSelected"
    case mediaAddAll = "media.addAll"
    case mediaConverted = "media.converted"
    case mediaProxyLabel = "media.proxyLabel"
    case mediaShowProxy = "media.showProxy"
    case mediaHideProxy = "media.hideProxy"
    case mediaPreviewOriginal = "media.previewOriginal"
    case mediaPreviewProxy = "media.previewProxy"
    case mediaPreviewR3D = "media.previewR3D"
    case mediaPreviewLoading = "media.previewLoading"
}

package enum L10n {
    package static let bundle = Bundle.module

    package static func string(_ key: LocalizationKey) -> String {
        bundle.localizedString(forKey: key.rawValue, value: nil, table: nil)
    }

    package static func string(_ key: LocalizationKey, _ arguments: CVarArg...) -> String {
        let format = bundle.localizedString(forKey: key.rawValue, value: nil, table: nil)
        return String(format: format, arguments: arguments)
    }
}
