import SwiftUI

struct ContentView: View {
    let session: CanvasSession
    let openFiles: () -> Void
    @State private var tool: WritingTool = .pencil
    @State private var inkColor: InkColor = .adaptive
    @State private var inkWidth: CGFloat = InkStroke.defaultWidth
    @State private var surface = CanvasReference()

    var body: some View {
        WritingSurface(
            session: session,
            tool: tool,
            inkColor: inkColor,
            inkWidth: inkWidth,
            revision: session.revision,
            openFiles: openFiles,
            reference: surface
        )
        .ignoresSafeArea()
        .overlay {
            ToolDock(
                tool: $tool,
                inkColor: $inkColor,
                inkWidth: $inkWidth,
                session: session
            ) { viewport in
                surface.fitViewport = viewport
                surface.canvas?.fitViewport = viewport
            }
        }
    }
}

private final class CanvasReference {
    weak var canvas: WritingCanvas?
    var fitViewport: CGRect?
}

private struct WritingSurface: UIViewRepresentable {
    let session: CanvasSession
    let tool: WritingTool
    let inkColor: InkColor
    let inkWidth: CGFloat
    let revision: Int
    let openFiles: () -> Void
    let reference: CanvasReference

    func makeUIView(context: Context) -> WritingCanvas {
        let canvas = WritingCanvas(session: session)
        canvas.onOpenFiles = openFiles
        canvas.fitViewport = reference.fitViewport
        reference.canvas = canvas
        return canvas
    }

    func updateUIView(_ view: WritingCanvas, context: Context) {
        view.tool = tool
        view.inkColor = inkColor
        view.inkWidth = inkWidth
        view.onOpenFiles = openFiles
        view.fitViewport = reference.fitViewport
        view.refreshDrawing(revision: revision)
    }
}
