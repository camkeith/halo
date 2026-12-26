import CoreGraphics
import Foundation
import Testing

@testable import HaloUI

/// Apple's twelve system calendar colors plus the extremes CD 7.1 names.
enum CalendarColorSamples {
    static let presets: [BlockRGB] = [
        BlockRGB(red: 1.0, green: 0.231, blue: 0.188), BlockRGB(red: 1.0, green: 0.584, blue: 0.0),
        BlockRGB(red: 1.0, green: 0.8, blue: 0.0), BlockRGB(red: 0.204, green: 0.78, blue: 0.349),
        BlockRGB(red: 0.0, green: 0.78, blue: 0.745), BlockRGB(red: 0.188, green: 0.69, blue: 0.78),
        BlockRGB(red: 0.196, green: 0.678, blue: 0.902), BlockRGB(red: 0.0, green: 0.478, blue: 1.0),
        BlockRGB(red: 0.345, green: 0.337, blue: 0.839), BlockRGB(red: 0.686, green: 0.322, blue: 0.871),
        BlockRGB(red: 1.0, green: 0.176, blue: 0.333), BlockRGB(red: 0.635, green: 0.518, blue: 0.369),
    ]
    static let extremes: [BlockRGB] = [
        BlockRGB(red: 1, green: 1, blue: 0), BlockRGB(red: 0, green: 0, blue: 1),
        BlockRGB(red: 0.98, green: 0.98, blue: 0.98), BlockRGB(red: 0.02, green: 0.02, blue: 0.02),
    ]
    static let all = presets + extremes
    static let gold = [
        HaloTokens.Color.goldInk, HaloTokens.Color.goldWash, HaloTokens.Color.markLight, HaloTokens.Color.markShadow,
    ]
}

@Suite struct EventBlockStyleTests {
    @MainActor @Test func negativeWidthCollapsesTheBlockAndDefaultTextSpan() {
        let color = BlockRGB(red: 0, green: 0.48, blue: 1)
        let view = EventBlockView(
            content: EventBlockContent(title: "Review", timeRange: "", startTime: ""),
            state: EventBlockState(), swatch: CalendarSwatch(light: color, dark: color),
            size: CGSize(width: -1, height: 48), titleSize: 13, increaseContrast: false)
        #expect(view.size == CGSize(width: 0, height: 48))
        #expect(view.textSpan == 0...0)
    }

    @Test func inkAndInk2AreReadableOnEveryTint() {
        #expect(CalendarColorSamples.presets.count == 12)
        for appearance in BlockAppearance.allCases {
            let ink = BlockRGB(HaloTokens.Color.ink, appearance)
            let ink2 = BlockRGB(HaloTokens.Color.ink2, appearance)
            for color in CalendarColorSamples.all {
                for level in BlockTintLevel.allCases {
                    let style = EventBlockStyle(color: color, appearance: appearance, level: level)
                    for fill in [style.fill, style.hoverFill] {
                        #expect(ink.contrast(with: fill) >= 4.5, "\(color) \(appearance) \(level)")
                        #expect(ink2.contrast(with: fill) >= 4.5, "\(color) \(appearance) \(level)")
                    }
                    #expect(style.opacity <= level.target(dark: appearance.isDark))
                    #expect(style.stripe == color)
                }
            }
        }
    }

    @Test func tintTargetsAndTheClamp() {
        #expect(BlockTintLevel.normal.target(dark: false) == 0.14)
        #expect(BlockTintLevel.normal.target(dark: true) == 0.22)
        #expect(BlockTintLevel.selected.target(dark: false) == 0.22)
        #expect(BlockTintLevel.selected.target(dark: true) == 0.30)
        #expect(BlockTintLevel.past.target(dark: false) == 0.07)
        // Blue in light needs no clamp; pure yellow in dark does.
        let blue = EventBlockStyle(color: BlockRGB(red: 0, green: 0.478, blue: 1), appearance: .light)
        #expect(blue.opacity == 0.14)
        let nearWhite = EventBlockStyle(color: BlockRGB(red: 0.98, green: 0.98, blue: 0.98), appearance: .dark)
        #expect(nearWhite.opacity < 0.22 && nearWhite.opacity > 0.2)
    }

    @Test func pastKeepsTheGrade() {
        for appearance in BlockAppearance.allCases {
            for color in CalendarColorSamples.all {
                let past = EventBlockStyle(color: color, appearance: appearance, level: .past)
                let normal = EventBlockStyle(color: color, appearance: appearance)
                #expect(past.opacity <= normal.opacity)
                #expect(BlockRGB(HaloTokens.Color.ink2, appearance).contrast(with: past.fill) >= 4.5)
            }
        }
        let rendering = EventBlockState(isPast: true).rendering(
            color: CalendarColorSamples.presets[0], appearance: .light)
        #expect(rendering.title == HaloTokens.Color.ink2)
    }

    @Test func nothingResolvesToAGoldToken() {
        let states =
            [
                EventBlockState(), EventBlockState(isHovered: true, isSelected: true, isFocused: true),
                EventBlockState(isSelected: true), EventBlockState(isPast: true),
                EventBlockState(progress: 0.5, minutesLeft: 18),
            ] + EventBlockStatus.allCases.map { EventBlockState(status: $0) }
        for state in states {
            for appearance in BlockAppearance.allCases {
                let rendering = state.rendering(color: BlockRGB(red: 1, green: 0.8, blue: 0), appearance: appearance)
                #expect(rendering.tokens.allSatisfy { !CalendarColorSamples.gold.contains($0) })
            }
        }
    }
}

@Suite struct EventBlockStateTests {
    private let color = BlockRGB(red: 0.0, green: 0.478, blue: 1.0)

    @Test func eachStateChangesOnlyItsChannel() {
        let base = EventBlockState().rendering(color: color, appearance: .light)
        var hover = EventBlockState(isHovered: true).rendering(color: color, appearance: .light)
        #expect(hover.isHovered && hover.fill(at: 0) == base.tint?.hoverFill)
        hover.isHovered = false
        #expect(hover == base)

        var selected = EventBlockState(isSelected: true, isFocused: true).rendering(color: color, appearance: .light)
        #expect(selected.selection == .focused && selected.selection.token == HaloTokens.Color.graphite)
        #expect(selected.selection.width == 2)
        #expect((selected.tint?.opacity ?? 0) > (base.tint?.opacity ?? 0))
        selected.selection = .none
        selected.tint = base.tint
        #expect(selected == base)
        let unfocused = EventBlockState(isSelected: true).rendering(color: color, appearance: .light)
        #expect(unfocused.selection.token == HaloTokens.Color.border)

        var progress = EventBlockState(progress: 0.4, minutesLeft: 18).rendering(color: color, appearance: .light)
        #expect(progress.split == 0.4 && progress.timeLeft == "18 min left")
        #expect(progress.fill(at: 0.2) == progress.beforeNowTint?.fill && progress.fill(at: 0.6) == base.tint?.fill)
        #expect(progress.selection == .none && !progress.isHovered)
        progress.split = nil
        progress.beforeNowTint = nil
        progress.timeLeft = nil
        #expect(progress == base)
    }

    @Test func everyPairStaysDistinguishable() {
        let channels = [
            (false, false, false), (true, false, false), (false, true, false), (false, false, true),
            (true, true, false), (true, false, true), (false, true, true), (true, true, true),
        ]
        for appearance in BlockAppearance.allCases {
            for sample in CalendarColorSamples.all {
                let renderings = channels.map { hovered, selected, inProgress in
                    EventBlockState(
                        isHovered: hovered, isSelected: selected, isFocused: selected,
                        progress: inProgress ? 0.5 : nil, minutesLeft: inProgress ? 18 : nil
                    ).rendering(color: sample, appearance: appearance)
                }
                for first in renderings.indices {
                    for second in renderings.indices where first < second {
                        #expect(renderings[first] != renderings[second])
                    }
                }
                // Hover is visible as a fill change (lightness or hue), not only as a flag.
                let plain = renderings[0].fill(at: 0.9)!
                let hovered = renderings[1].fill(at: 0.9)!
                #expect(plain.distance(to: hovered) >= 0.02, "\(sample) \(appearance)")
            }
        }
    }

    @Test func statusPatterns() {
        let declined = EventBlockState(status: .declined).rendering(color: color, appearance: .dark)
        #expect(declined.tint == nil && declined.statusOutline == .solid && declined.isTitleStruck)
        #expect(declined.title == HaloTokens.Color.ink2)
        let tentative = EventBlockState(status: .tentative).rendering(color: color, appearance: .dark)
        #expect(tentative.hasHatch && tentative.statusOutline == .none)
        let needsReply = EventBlockState(status: .needsReply).rendering(color: color, appearance: .dark)
        #expect(needsReply.statusOutline == .dashed && needsReply.hasReplyDot)
        let canceled = EventBlockState(status: .canceled).rendering(color: color, appearance: .dark)
        #expect(canceled.isTitleStruck && canceled.caption == "Canceled")
    }

    @Test func todaysColumnUsesSurfaceInsideWorkingHours() {
        let start = 8 * 60
        let end = 18 * 60
        #expect(
            CalendarColumnGround.token(isToday: true, minute: 600, dayStart: start, dayEnd: end)
                == HaloTokens.Color.surface)
        #expect(
            CalendarColumnGround.token(isToday: true, minute: 420, dayStart: start, dayEnd: end)
                == HaloTokens.Color.sunken)
        #expect(
            CalendarColumnGround.token(isToday: false, minute: 600, dayStart: start, dayEnd: end)
                == HaloTokens.Color.ground)
        #expect(
            CalendarColumnGround.token(isToday: false, minute: 1080, dayStart: start, dayEnd: end)
                == HaloTokens.Color.sunken)
    }
}
