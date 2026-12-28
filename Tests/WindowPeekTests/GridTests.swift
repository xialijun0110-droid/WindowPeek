import Foundation
import Testing
@testable import WindowPeek

@Test func layoutsContainEveryWindow() {
    for screen in [CGSize(width: 1024, height: 700), CGSize(width: 1440, height: 850), CGSize(width: 2880, height: 1600)] {
        for count in [1, 2, 5, 11, 24, 100] {
            for columns in [0, 1, 3, 8] {
                let grid = Grid(count: count, screen: screen, preferredWidth: 248, fixedColumns: columns)
                #expect(grid.viewport.width < screen.width)
                #expect(grid.viewport.height + 68 < screen.height)
                #expect(grid.move(from: 0, horizontal: -1) == count - 1)
                #expect(grid.move(from: count - 1, horizontal: 1) == 0)
                for i in 0..<count {
                    #expect(CGRect(origin: .zero, size: grid.canvas).contains(grid.frame(i)))
                    #expect((0..<count).contains(grid.move(from: i, vertical: -1)))
                    #expect((0..<count).contains(grid.move(from: i, vertical: 1)))
                }
            }
        }
    }
}

@Test func lastRowIsCentered() {
    let grid = Grid(count: 11, screen: CGSize(width: 1512, height: 944), preferredWidth: 248, fixedColumns: 0)
    #expect(grid.columns == 6)
    #expect(grid.frame(8).midX == grid.canvas.width / 2)
    #expect(grid.move(from: 5, vertical: 1) == 10)
    #expect(grid.move(from: 2, horizontal: -25) == 10)
}

@Test func windowSearch() {
    let item = WindowEntry(id: 1, pid: 10, appName: "Studio", title: "项目总览.swift", frame: .zero, onScreen: true)
    #expect(item.matches("studio 总览"))
    #expect(item.matches("SWIFT  项目"))
    #expect(item.matches("  "))
    #expect(!item.matches("PDF"))
}
