import Foundation

enum CameraTools {
    static var all: [MCPTool] { [listCameras, captureSnapshot] }

    static let listCameras = MCPTool(
        name: "list_cameras",
        description: "List all HomeKit cameras.",
        riskTier: .read
    ) { _ in
        let cameras = await MainActor.run { CameraManager.shared.listCameras() }
        log("  -> Found \(cameras.count) cameras")
        return ["cameras": cameras, "count": cameras.count]
    }

    static let captureSnapshot = MCPTool(
        name: "capture_snapshot",
        description: "Capture a snapshot from a HomeKit camera. Returns base64-encoded JPEG image.",
        inputSchema: [
            "type": "object",
            "properties": ["name": ["type": "string", "description": "The name of the camera"]],
            "required": ["name"]
        ],
        riskTier: .read,
        timeout: 35
    ) { arguments in
        let name = arguments["name"] as? String ?? ""
        let imageData = try await CameraManager.shared.captureSnapshot(cameraName: name)
        log("  -> Snapshot for '\(name)'")
        return [
            "success": true,
            "camera": name,
            "image": imageData.base64EncodedString(),
            "mimeType": "image/jpeg",
            "size": imageData.count
        ]
    }
}
