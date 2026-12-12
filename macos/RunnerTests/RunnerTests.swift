import Cocoa
import XCTest
@testable import Runner

class RunnerTests: XCTestCase {
  func testFinderDeliveryBeforeDartStarts() {
    let documents = DesktopDocuments()
    let one = URL(fileURLWithPath: "/tmp/Travel plan.pages")
    let two = URL(fileURLWithPath: "/tmp/旅程.numbers")
    let remote = URL(string: "https://example.org/letter.docx")!
    XCTAssertTrue(documents.responds(to: NSSelectorFromString("handleOpenURLs:")))
    XCTAssertFalse(documents.handleOpen([remote]))
    XCTAssertTrue(documents.handleOpen([one]))
    XCTAssertTrue(documents.handleOpen([remote, two]))
    XCTAssertEqual(documents.takeFiles(), [one.path, two.path])
    XCTAssertTrue(documents.takeFiles().isEmpty)
  }

  func testEnginesAreInTheRunningApp() throws {
    let process = try XCTUnwrap(dlopen(nil, RTLD_NOW))
    defer { dlclose(process) }
    for name in ["pdf", "text", "word", "sheet", "slide", "archive"] {
      let file = try XCTUnwrap(Bundle.main.privateFrameworksURL)
        .appendingPathComponent("lib\(name)_ffi.dylib")
      XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
      XCTAssertNotNil(dlsym(process, "\(name)_core_version"), "Missing \(name) engine")
    }
  }
}
