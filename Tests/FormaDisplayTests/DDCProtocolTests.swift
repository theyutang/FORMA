import FormaCore
@testable import FormaDisplay
import Testing

@Suite("DDC/CI VCP Packet Codec & Validation")
struct DDCProtocolTests {
    @Test("Encodes Get VCP packet with exact VESA XOR checksum")
    func encodeGetVCPPacket() {
        let packet = DDCProtocol.encodeGetVCP(0x10)
        // Expected: [0x82, 0x01, 0x10, 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x10 = 0xAC]
        #expect(packet == [0x82, 0x01, 0x10, 0xAC])

        let volumePacket = DDCProtocol.encodeGetVCP(0x62)
        // 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x62 = 0xDE
        #expect(volumePacket == [0x82, 0x01, 0x62, 0xDE])
    }

    @Test("Encodes Set VCP packet for 8-bit and 16-bit values")
    func encodeSetVCPPacket() {
        let packet75 = DDCProtocol.encodeSetVCP(0x10, value: 75)
        let expectedChk75: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x00 ^ 75
        #expect(packet75 == [0x84, 0x03, 0x10, 0x00, 75, expectedChk75])

        let packet16Bit = DDCProtocol.encodeSetVCP(0x10, value: 0x01F4)
        let expectedChk16: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x10 ^ 0x01 ^ 0xF4
        #expect(packet16Bit == [0x84, 0x03, 0x10, 0x01, 0xF4, expectedChk16])
    }

    @Test("Decodes valid VCP Get reply with standard 0x50 seed and firmware 0x6F seed")
    func decodeValidVCPReply() throws {
        var frame: [UInt8] = [
            0x6E, // source
            0x88, // length
            0x02, // reply opcode
            0x00, // resultCode = supported
            0x10, // VCP brightness
            0x00, // continuous parameter
            0x00, 0x64, // max = 100
            0x00, 0x4B  // current = 75
        ]
        let stdChecksum = DDCProtocol.xorChecksum(seed: 0x50, bytes: frame[0..<10])
        frame.append(stdChecksum)

        let decoded = try DDCProtocol.decodeGetVCPReply(frame, expectedCode: 0x10).get()
        #expect(decoded.vcpCode == 0x10)
        #expect(decoded.resultCode == 0x00)
        #expect(decoded.maxValue == 100)
        #expect(decoded.currentValue == 75)
        #expect(decoded.checksumMatchedStandardSeed == true)
        #expect(decoded.isSupported(isContinuous: true) == true)

        // Verify HDMI monitor quirk using 0x6F seed
        var quirkFrame = Array(frame.prefix(10))
        let quirkChecksum = DDCProtocol.xorChecksum(seed: 0x6F, bytes: quirkFrame[0..<10])
        quirkFrame.append(quirkChecksum)

        let quirkDecoded = try DDCProtocol.decodeGetVCPReply(quirkFrame, expectedCode: 0x10).get()
        #expect(quirkDecoded.currentValue == 75)
        #expect(quirkDecoded.checksumMatchedStandardSeed == false)
    }

    @Test("Marks resultCode != 0 as unsupported and rejects malformed frames")
    func decodeUnsupportedAndMalformedFrames() throws {
        // Unsupported VCP (resultCode == 0x01)
        var unsupportedFrame: [UInt8] = [
            0x6E, 0x88, 0x02, 0x01, 0x8D, 0x00, 0x00, 0x02, 0x00, 0x02
        ]
        unsupportedFrame.append(DDCProtocol.xorChecksum(seed: 0x50, bytes: unsupportedFrame[0..<10]))

        let unsupportedReply = try DDCProtocol.decodeGetVCPReply(unsupportedFrame, expectedCode: 0x8D).get()
        #expect(unsupportedReply.isSupported(isContinuous: false) == false)

        // Blank all-zero frame
        let zeroResult = DDCProtocol.decodeGetVCPReply([UInt8](repeating: 0, count: 11), expectedCode: 0x10)
        #expect(zeroResult == .failure(.blankFrame))

        // Mismatched VCP code echo
        var wrongCodeFrame: [UInt8] = [
            0x6E, 0x88, 0x02, 0x00, 0x12, 0x00, 0x00, 0x64, 0x00, 0x32
        ]
        wrongCodeFrame.append(DDCProtocol.xorChecksum(seed: 0x50, bytes: wrongCodeFrame[0..<10]))
        let wrongCodeResult = DDCProtocol.decodeGetVCPReply(wrongCodeFrame, expectedCode: 0x10)
        #expect(wrongCodeResult == .failure(.mismatchedVCPCode(expected: 0x10, actual: 0x12)))

        // Corrupted checksum
        var corruptedFrame = frameWithBadChecksum()
        corruptedFrame[10] ^= 0x3C
        let badChkResult = DDCProtocol.decodeGetVCPReply(corruptedFrame, expectedCode: 0x10)
        if case .failure(.checksumMismatch) = badChkResult {
            #expect(Bool(true))
        } else {
            Issue.record("Expected checksumMismatch failure")
        }
    }

    @Test("Parses Apple Silicon dispext<N> pipe index and normalizes values")
    func pipeIndexAndNormalization() {
        let m4Path = "IOService:/AppleARMPE/arm-io/AppleT8132IO/dispext0:dcpav-service-epic:0/DCPAVServiceProxy"
        #expect(IOAVServiceTransport.parseExternalPipeIndex(from: m4Path) == 0)

        let secondExtPath = "IOService:/AppleARMPE/dispext2:dcpav-service-epic:0/DCPAVServiceProxy"
        #expect(IOAVServiceTransport.parseExternalPipeIndex(from: secondExtPath) == 2)

        let embeddedPath = "IOService:/AppleARMPE/disp0:dcpav-service-epic:0/DCPAVServiceProxy"
        #expect(IOAVServiceTransport.parseExternalPipeIndex(from: embeddedPath) == nil)

        #expect(DDCProtocol.rawValue(fromNormalized: 0.75, max: 100) == 75)
        #expect(DDCProtocol.rawValue(fromNormalized: 1.5, max: 100) == 100)
        #expect(DDCProtocol.rawValue(fromNormalized: -0.3, max: 100) == 0)
        #expect(DDCProtocol.normalizedValue(current: 50, max: 100) == 0.5)
    }

    private func frameWithBadChecksum() -> [UInt8] {
        var frame: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x64, 0x00, 0x50]
        frame.append(DDCProtocol.xorChecksum(seed: 0x50, bytes: frame[0..<10]))
        return frame
    }
}
