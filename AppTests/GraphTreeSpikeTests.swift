#if DEBUG
    import Synchronization
    import Testing

    @testable import Halo

    @Suite struct GraphTreeSpikeTests {
        @Test func parallelQuadrantsMatchSerialReduction() async throws {
            let points = fixture
            let parallel = try await GraphTreeSpike.build(points)
            let serial = try await GraphTreeSpike.build(points, parallel: false)
            for index in [0, 39, 245, 511] {
                let a = parallel.force(at: index, theta: 0.9)
                let b = serial.force(at: index, theta: 0.9)
                #expect(abs(a.x - b.x) < 1e-10)
                #expect(abs(a.y - b.y) < 1e-10)
            }
        }

        @Test func sampledForcesStayWithinToleranceOfDirectSum() async throws {
            let points = fixture
            let tree = try await GraphTreeSpike.build(points)
            for index in [0, 39, 245, 511] {
                let point = points[index]
                var direct = SIMD2<Double>.zero
                var magnitude = 0.0
                for (otherIndex, other) in points.enumerated() where index != otherIndex {
                    let delta = point - other
                    let squared = delta.x * delta.x + delta.y * delta.y + 1
                    let contribution = delta / squared
                    direct += contribution
                    magnitude += (contribution.x * contribution.x + contribution.y * contribution.y).squareRoot()
                }
                let exact = tree.force(at: index, theta: 0)
                #expect(abs(exact.x - direct.x) < 1e-10)
                #expect(abs(exact.y - direct.y) < 1e-10)
                let error = tree.force(at: index, theta: 0.9) - direct
                #expect((error.x * error.x + error.y * error.y).squareRoot() < 0.03 * magnitude)
            }
        }

        @Test func handlesEmptyAndCoincidentInputs() async throws {
            let empty = try await GraphTreeSpike.build([])
            #expect(empty.force(at: 0, theta: 0.9) == .zero)
            let coincident = try await GraphTreeSpike.build(Array(repeating: SIMD2(2, 3), count: 64))
            #expect(coincident.force(at: 12, theta: 0.9) == .zero)
        }

        @Test func cancelledBuildStopsAtChunkBoundary() async {
            let points = fixture
            let checkpoints = Mutex(0)
            await #expect(throws: CancellationError.self) {
                _ = try await GraphTreeSpike.build(
                    points,
                    checkpoint: {
                        let count = checkpoints.withLock { value in
                            value += 1
                            return value
                        }
                        // After input validation, interrupt the first partition chunk.
                        if count == 4 { throw CancellationError() }
                    })
            }
            #expect(checkpoints.withLock { $0 } == 4)
        }

        private var fixture: [SIMD2<Double>] {
            (0..<512).map { index in
                let x: Double = Double(index % 32) * 3 + Double(index % 7) * 0.2 - 46
                let y: Double = Double(index / 32) * 4 - 30
                return SIMD2(x, y)
            }
        }
    }
#endif
