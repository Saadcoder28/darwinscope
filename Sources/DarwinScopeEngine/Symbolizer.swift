import Darwin
import Foundation
import MachO

/// A sampled address with the function it belongs to.
public struct StackFrame: Sendable, Hashable {
    public var address: UInt64
    /// Nil when the address is in no known function. C names have no leading underscore; Swift
    /// names stay mangled.
    public var function: String?
    /// File name of the program or library that contains the address, if known.
    public var image: String?
}

/// Names the functions in a target's stacks. Make one after launch and use it for that target
/// only: programs are loaded at a different address each time.
public struct Symbolizer: Sendable {
    private let program: MachOSymbols
    private let programName: String
    /// Where the program was loaded, minus the address it was linked for.
    private let slide: UInt64
    /// Load addresses of everything in the target.
    private let images: Set<UInt64>

    init(program: MachOSymbols, name: String, loadAddress: UInt64, images: Set<UInt64>) {
        self.program = program
        programName = name
        slide = loadAddress &- program.text.lowerBound
        self.images = images
    }

    public func frames(of sample: StackSample) -> [StackFrame] {
        var frames = sample.addresses.enumerated().map { index, address in
            // A return address points after the call, which can be past the end of a function
            // that ends with one. The innermost address is the instruction itself.
            frame(at: address, lookingUp: index == 0 ? address : address &- 1)
        }
        // The caller that a function without a frame hides. After a call of its own, a function's
        // link register points into itself, and before one it repeats the address on the stack.
        if sample.linkAddress != 0, let innermost = frames.first, sample.addresses.dropFirst().first != sample.linkAddress {
            let caller = frame(at: sample.linkAddress, lookingUp: sample.linkAddress &- 1)
            if let name = caller.function, name != innermost.function { frames.insert(caller, at: 1) }
        }
        return frames
    }

    /// The function of the program that was running, or that called into a system library. With
    /// `candidates`, the innermost one of those, so that helpers count towards their caller.
    /// Cheaper than `frames(of:)`, because it does not look anything up in system libraries.
    func innermostProgramFunction(of sample: StackSample, among candidates: Set<String>? = nil) -> String? {
        func function(at target: UInt64) -> String? {
            let linked = target &- slide
            guard program.text.contains(linked), let function = program.function(at: linked),
                  candidates?.contains(function) ?? true else { return nil }
            return function
        }
        guard let innermost = sample.addresses.first else { return nil }
        // The link register second: an outdated one nearly always points into the innermost function.
        return function(at: innermost) ?? function(at: sample.linkAddress &- 1)
            ?? sample.addresses.dropFirst().lazy.compactMap { function(at: $0 &- 1) }.first
    }

    private func frame(at address: UInt64, lookingUp target: UInt64) -> StackFrame {
        let linked = target &- slide
        if program.text.contains(linked) {
            return StackFrame(address: address, function: program.function(at: linked), image: programName)
        }
        // System libraries are mapped at the same address in every process until the next restart,
        // so this process can look them up in itself. The load address must match the target's.
        var info = Dl_info()
        guard dladdr(UnsafeRawPointer(bitPattern: UInt(target)), &info) != 0, let base = info.dli_fbase,
              images.contains(UInt64(UInt(bitPattern: base)))
        else { return StackFrame(address: address, function: nil, image: nil) }
        return StackFrame(
            address: address,
            function: info.dli_sname.map { String(cString: $0) },
            image: info.dli_fname.map { URL(filePath: String(cString: $0)).lastPathComponent }
        )
    }
}

/// The function symbols of a 64-bit Mach-O file, at the addresses it was linked for.
struct MachOSymbols: Sendable {
    struct Symbol: Sendable {
        var address: UInt64
        /// Where the section that holds the function ends.
        var sectionEnd: UInt64
        var name: String
    }

    /// The executable segment.
    let text: Range<UInt64>
    /// Sorted by address.
    let functions: [Symbol]

    /// Nil when the data is not a complete, single-architecture 64-bit Mach-O file.
    init?(_ data: Data) {
        guard let header = data.read(mach_header_64.self, at: 0), header.magic == MH_MAGIC_64 else { return nil }
        var text: Range<UInt64>?
        var table: symtab_command?
        /// The end of every section in the file, in order. Symbols refer to them by number, from 1.
        var sectionEnds: [UInt64] = []
        var offset = MemoryLayout<mach_header_64>.size
        for _ in 0..<header.ncmds {
            guard let command = data.read(load_command.self, at: offset),
                  command.cmdsize >= UInt32(MemoryLayout<load_command>.size) else { return nil }
            switch command.cmd {
            case UInt32(LC_SEGMENT_64):
                guard let segment = data.read(segment_command_64.self, at: offset) else { return nil }
                let name = withUnsafeBytes(of: segment.segname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                let (end, overflow) = segment.vmaddr.addingReportingOverflow(segment.vmsize)
                if name == SEG_TEXT, !overflow { text = segment.vmaddr..<end }
                for index in 0..<Int(segment.nsects) {
                    let position = offset + MemoryLayout<segment_command_64>.size + index * MemoryLayout<section_64>.stride
                    guard let section = data.read(section_64.self, at: position) else { return nil }
                    sectionEnds.append(section.addr &+ section.size)
                }
            case UInt32(LC_SYMTAB):
                table = data.read(symtab_command.self, at: offset)
            default: break
            }
            offset += Int(command.cmdsize)
        }
        guard let text, let table else { return nil }

        var functions: [Symbol] = []
        for index in 0..<Int(table.nsyms) {
            guard let entry = data.read(nlist_64.self, at: Int(table.symoff) + index * MemoryLayout<nlist_64>.stride)
            else { return nil }
            // Skip debugger entries and symbols that are not defined in this file.
            let section = Int(entry.n_sect) - 1
            guard Int32(entry.n_type) & N_STAB == 0, Int32(entry.n_type) & N_TYPE == N_SECT, text.contains(entry.n_value),
                  sectionEnds.indices.contains(section),
                  let name = data.string(at: Int(table.stroff) + Int(entry.n_un.n_strx), before: Int(table.stroff) + Int(table.strsize)),
                  // The header is a symbol too, but no function.
                  name != "__mh_execute_header"
            else { continue }
            functions.append(Symbol(address: entry.n_value, sectionEnd: sectionEnds[section], name: name.hasPrefix("_") ? String(name.dropFirst()) : name))
        }
        self.text = text
        self.functions = functions.sorted { $0.address < $1.address }
    }

    /// The last function that starts at or before the address, in the same section. The file does
    /// not say where a function ends, so an address in one without a symbol gets the name of its
    /// predecessor. The section limit keeps the linker's jump stubs, which have no symbols, from
    /// being counted as the last function before them.
    func function(at address: UInt64) -> String? {
        var low = 0, high = functions.count
        while low < high {
            let middle = (low + high) / 2
            if functions[middle].address <= address { low = middle + 1 } else { high = middle }
        }
        guard low > 0, address < functions[low - 1].sectionEnd else { return nil }
        return functions[low - 1].name
    }
}

private extension Data {
    /// For plain C structures only. They may be unaligned in the file, so the bytes are copied.
    func read<T>(_ type: T.Type, at offset: Int) -> T? {
        guard offset >= 0, offset <= count - MemoryLayout<T>.size else { return nil }
        return withUnsafeTemporaryAllocation(of: type, capacity: 1) { value in
            _ = copyBytes(to: UnsafeMutableRawBufferPointer(value), from: (startIndex + offset)..<(startIndex + offset + MemoryLayout<T>.size))
            return value[0]
        }
    }

    func string(at offset: Int, before end: Int) -> String? {
        guard offset >= 0, offset < end, end <= count else { return nil }
        let bytes = self[(startIndex + offset)..<(startIndex + end)].prefix { $0 != 0 }
        return bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self)
    }
}
