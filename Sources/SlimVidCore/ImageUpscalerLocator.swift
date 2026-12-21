import Foundation

public enum ImageUpscalerLocator {
    public static func defaultCandidateDirectories() -> [URL] {
        var dirs: [URL] = []
        let fm = FileManager.default

        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            dirs.append(appSupport.appendingPathComponent("SlimVid/upscaler", isDirectory: true))
        } else {
            dirs.append(fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/SlimVid/upscaler", isDirectory: true))
        }

        dirs.append(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/upscaler", isDirectory: true))
        dirs.append(URL(fileURLWithPath: "/Applications/SlimVid.app/Contents/Resources/upscaler", isDirectory: true))
        dirs.append(URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true))
        dirs.append(URL(fileURLWithPath: "/usr/local/bin", isDirectory: true))
        return dirs
    }

    public static func locate(
        candidateDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) throws -> UpscalerInstallation {
        let dirs = candidateDirectories ?? defaultCandidateDirectories()
        var searched: [String] = []

        for dir in dirs {
            let binaryURL = dir.appendingPathComponent("upscayl-bin", isDirectory: false)
            let binPath = binaryURL.path(percentEncoded: false)
            searched.append(binPath)

            guard fileManager.isExecutableFile(atPath: binPath) else {
                continue
            }

            let modelsDir = resolveModelsDirectory(near: dir, fileManager: fileManager)
            let available = discoverModels(in: modelsDir, fileManager: fileManager)
            if !available.isEmpty {
                return UpscalerInstallation(
                    binaryURL: binaryURL,
                    modelsDirectoryURL: modelsDir,
                    availableModels: available
                )
            }
        }

        throw SlimVidImageError.upscalerNotInstalled(searchedPaths: searched)
    }

    private static func resolveModelsDirectory(near binaryDir: URL, fileManager: FileManager) -> URL {
        let sibling = binaryDir.appendingPathComponent("models", isDirectory: true)
        if fileManager.fileExists(atPath: sibling.path(percentEncoded: false)) {
            return sibling
        }
        let appSupportModels = fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SlimVid/upscaler/models", isDirectory: true)
        return appSupportModels
    }

    private static func discoverModels(in modelsDir: URL, fileManager: FileManager) -> [UpscaleModel] {
        UpscaleModel.allCases.filter { model in
            let binPath = modelsDir.appendingPathComponent("\(model.modelName).bin").path(percentEncoded: false)
            let paramPath = modelsDir.appendingPathComponent("\(model.modelName).param").path(percentEncoded: false)
            return fileManager.fileExists(atPath: binPath) && fileManager.fileExists(atPath: paramPath)
        }
    }
}
