#if DEBUG
    import AppKit
    import HaloUI

    /// A bounded synthetic grid, independent of the library, layout solver and store. IDs are cell indices.
    struct GraphRendererSpikeScene {
        static let maxCount = 20_000
        let count: Int
        let columns: Int
        let rows: Int

        init(count: Int) {
            self.count = min(max(count, 1), Self.maxCount)
            columns = Int(ceil(sqrt(Double(self.count))))
            rows = (self.count + columns - 1) / columns
        }

        func center(of id: Int, in size: CGSize) -> CGPoint? {
            guard (0..<count).contains(id), size.width > 0, size.height > 0 else { return nil }
            return CGPoint(
                x: (CGFloat(id % columns) + 0.5) * size.width / CGFloat(columns),
                y: (CGFloat(id / columns) + 0.5) * size.height / CGFloat(rows))
        }

        func radius(in size: CGSize) -> CGFloat {
            min(size.width / CGFloat(columns), size.height / CGFloat(rows)) * 0.32
        }

        func hit(at point: CGPoint, in size: CGSize) -> Int? {
            guard size.width > 0, size.height > 0, point.x >= 0, point.x < size.width,
                point.y >= 0, point.y < size.height
            else { return nil }
            let column = Int(point.x / size.width * CGFloat(columns))
            let row = Int(point.y / size.height * CGFloat(rows))
            let id = row * columns + column
            guard let center = center(of: id, in: size) else { return nil }
            let radius = radius(in: size)
            let x = abs(point.x - center.x) / radius
            let y = abs(point.y - center.y) / radius
            let inside =
                switch id % 3 {
                case 0: x * x + y * y <= 1
                case 1: max(x, y) <= 1
                default: x + y <= 1
                }
            return inside ? id : nil
        }
    }

    struct GraphRendererSpikeFrame: Equatable {
        let size: CGSize
        let scale: CGFloat
        let ground: UInt32
        let ink: UInt32
        let border: UInt32
        let selection: UInt32

        init(size: CGSize, scale: CGFloat, appearance: NSAppearance.Name) {
            self.size = size
            self.scale = scale
            ground = HaloTokens.Color.ground.value(for: appearance)
            ink = HaloTokens.Color.ink.value(for: appearance)
            border = HaloTokens.Color.border.value(for: appearance)
            selection = HaloTokens.Color.graphite.value(for: appearance)
        }

        var drawableSize: CGSize {
            CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        }
    }

    struct GraphRendererSpikeActivity {
        let visible: Bool
        let active: Bool
        let dirty: Bool

        var wantsLink: Bool { visible && active }
        var wantsFrame: Bool { visible && (active || dirty) }
    }

    enum GraphRendererSpikeFixture {
        static let flag = "-HaloGraphRendererSpike"

        static func requestedCount(_ arguments: [String]) -> Int? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1),
                let count = Int(arguments[index + 1]), (1...GraphRendererSpikeScene.maxCount).contains(count)
            else { return nil }
            return count
        }

        static var state: LibraryWindowState {
            LibraryWindowState(registry: LibrarySectionRegistry(shipped: [.graph]), destination: .section(.graph))
        }
    }
#endif
