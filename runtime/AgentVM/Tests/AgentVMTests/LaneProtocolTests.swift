import Testing
@testable import AgentVM

@Test
func parsesOutputAndExitCodeBetweenMarkers() {
    let buffer = "~ # printf '%s%s\\n' '__AIA_' 'BEGIN_ab' ...\r\n__AIA_BEGIN_ab\r\nhello\nworld\n__AIA_END_ab 3\r\n~ # "
    let result = LaneProtocol.parse(buffer, nonce: "ab")
    #expect(result?.output == "hello\nworld\n")
    #expect(result?.exitCode == 3)
}

@Test
func echoedInputNeverMatchesTheMarker() {
    let echoed = LaneProtocol.frame("ls", nonce: "n1")
    #expect(LaneProtocol.parse(echoed, nonce: "n1") == nil)
}

@Test
func incompleteOutputIsNotAResult() {
    #expect(LaneProtocol.parse("__AIA_BEGIN_x\npartial", nonce: "x") == nil)
    #expect(LaneProtocol.parse("__AIA_BEGIN_x\nout\n__AIA_END_x 0", nonce: "x") == nil)  // no newline yet
}

@Test
func anotherCommandsMarkerDoesNotEndThisOne() {
    let buffer = "__AIA_BEGIN_me\nfake __AIA_END_other 0\nreal\n__AIA_END_me 0\n"
    #expect(LaneProtocol.parse(buffer, nonce: "me")?.output == "fake __AIA_END_other 0\nreal\n")
}

@Test
func quotingSurvivesSingleQuotes() {
    #expect(LaneProtocol.shellQuote("it's") == "'it'\\''s'")
    #expect(LaneProtocol.frame("echo 'a'", nonce: "z").contains("'echo '\\''a'\\'''"))
    #expect(LaneProtocol.frame("echo 'a'", nonce: "z", isolate: false).contains("sh -c 'echo '\\''a'\\'''"))
}

@Test
func framesIsolateByDefault() {
    #expect(LaneProtocol.frame("true", nonce: "q").contains("unshare -p -f -m -u -i --mount-proc"))
    #expect(!LaneProtocol.frame("true", nonce: "q", isolate: false).contains("unshare"))
}

@Test
func ordinaryLanesDropRootAndPrivilegedOnesKeepIt() {
    let plain = LaneProtocol.frame("id", nonce: "q")
    #expect(plain.contains("su -s /bin/sh lane") && plain.contains("lanetmp /tmp"))
    #expect(!LaneProtocol.frame("id", nonce: "q", privileged: true).contains("su -s"))
    #expect(LaneProtocol.bootstrap(lanes: 2, nonce: "b").contains("chmod 600 /dev/hvc*"))
}

@Test
func bootstrapOpensAShellOnEveryOtherPort() {
    let script = LaneProtocol.bootstrap(lanes: 3, nonce: "b")
    #expect(script.contains("/dev/hvc1") && script.contains("/dev/hvc2") && !script.contains("/dev/hvc3"))
}

@Test
func bootstrapAndProbeAnswersParse() {
    // What the guest prints when each line runs (BEGIN then END), minus the echo.
    let ran = "__AIA_BEGIN_k\n__AIA_END_k 0\n"
    #expect(LaneProtocol.parse(ran, nonce: "k")?.exitCode == 0)
    #expect(LaneProtocol.bootstrap(lanes: 2, nonce: "k").contains("'BEGIN_k'"))
    #expect(LaneProtocol.probe(nonce: "k").contains("'BEGIN_k'"))
    #expect(LaneProtocol.parse(LaneProtocol.probe(nonce: "k"), nonce: "k") == nil)  // echo only
}

@Test
func noncesAreFreshAndHex() {
    let a = LaneProtocol.newNonce(), b = LaneProtocol.newNonce()
    #expect(a != b && a.count == 24 && a.allSatisfy(\.isHexDigit))
}
