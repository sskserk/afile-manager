import Foundation
import Testing
@testable import BrowserCore

/// 030 T014: askpass prompt classification (research R7) and the changed-host-key parse (R8).
@Suite struct SSHPromptsTests {
    let password = ConnectionAuth.password(storage: .keychain)
    let key = ConnectionAuth.keyFile(path: "/Users/x/.ssh/id_ed25519", savePassphrase: false)

    @Test func passwords() {
        #expect(AskPassPrompt.classify(text: "deploy@prod.example.com's password: ", kind: nil, method: password)
            == .password(user: "deploy", host: "prod.example.com"))
        #expect(AskPassPrompt.classify(text: "(deploy@prod.example.com) Password: ", kind: "", method: password)
            == .password(user: "deploy", host: "prod.example.com"))
        #expect(AskPassPrompt.classify(text: "Password:", kind: nil, method: password) == .password(user: nil, host: nil))
        // With a key or the agent, a bare "Password:" is the server's own question.
        #expect(AskPassPrompt.classify(text: "Password:", kind: nil, method: .agent) == .other("Password:"))
    }

    @Test func passphrases() {
        #expect(AskPassPrompt.classify(text: "Enter passphrase for key '/Users/x/.ssh/id_ed25519': ", kind: nil, method: key)
            == .passphrase(path: "/Users/x/.ssh/id_ed25519"))
        #expect(AskPassPrompt.classify(text: "Enter passphrase for \"/Users/x/.ssh/my key\": ", kind: nil, method: key)
            == .passphrase(path: "/Users/x/.ssh/my key"))
        #expect(AskPassPrompt.classify(text: "Enter passphrase for /Users/x/.ssh/id_rsa:", kind: nil, method: .agent)
            == .passphrase(path: "/Users/x/.ssh/id_rsa"))
    }

    @Test func hostKeys() {
        let text = """
        The authenticity of host '[prod.example.com]:2222 ([203.0.113.5]:2222)' can't be established.
        ED25519 key fingerprint is SHA256:abcDEF123+/xyz.
        This key is not known by any other names.
        Are you sure you want to continue connecting (yes/no/[fingerprint])?
        """
        #expect(AskPassPrompt.classify(text: text, kind: "confirm", method: key)
            == .hostKey(HostKeyQuestion(host: "prod.example.com", port: 2222, keyType: "ED25519",
                                        fingerprint: "SHA256:abcDEF123+/xyz")))
        let plain = """
        The authenticity of host 'prod.example.com (203.0.113.5)' can't be established.
        ECDSA key fingerprint is SHA256:Zz9.
        Are you sure you want to continue connecting (yes/no/[fingerprint])?
        """
        let question = HostKeyQuestion(host: "prod.example.com", port: nil, keyType: "ECDSA", fingerprint: "SHA256:Zz9")
        #expect(AskPassPrompt.classify(text: plain, kind: "confirm", method: .agent) == .hostKey(question))
        #expect(question.hostText == "prod.example.com")
        #expect(HostKeyQuestion(host: "h", port: 2222, keyType: "RSA", fingerprint: "SHA256:x").hostText == "[h]:2222")
    }

    @Test func anythingElseIsOther() {
        for text in ["Verification code: ", "(deploy@h) Verification code:", "Something new?", ""] {
            #expect(AskPassPrompt.classify(text: text, kind: nil, method: password) == .other(text))
        }
        // A broken host-key prompt degrades to a question shown verbatim.
        let broken = "The authenticity of host 'h' can't be established.\nno fingerprint here"
        #expect(AskPassPrompt.classify(text: broken, kind: "confirm", method: .agent) == .other(broken))
    }

    @Test func changedHostKey() throws {
        let stderr = """
        @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
        @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
        @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
        IT IS POSSIBLE THAT SOMEONE IS DOING SOMETHING NASTY!
        Someone could be eavesdropping on you right now (man-in-the-middle attack)!
        It is also possible that a host key has just been changed.
        The fingerprint for the ED25519 key sent by the remote host is
        SHA256:NewKey123.
        Please contact your system administrator.
        Add correct host key in /Users/u/.ssh/known_hosts to get rid of this message.
        Offending ED25519 key in /Users/u/.ssh/known_hosts:12
        Host key for [127.0.0.1]:2222 has changed and you have requested strict checking.
        Host key verification failed.
        """
        let change = try #require(HostKeyChange.parse(stderr))
        #expect(change == HostKeyChange(host: "[127.0.0.1]:2222", keyType: "ED25519", fingerprint: "SHA256:NewKey123",
                                        file: "/Users/u/.ssh/known_hosts", line: 12))
        #expect(change.fixCommand == "ssh-keygen -R \"[127.0.0.1]:2222\"")
        #expect(HostKeyChange.parse("Host key verification failed.") == nil)
    }
}

/// 030 T014: stderr to plain-language errors (research R13), with the app's own path.
@Suite struct SSHFailureTests {
    let context = RemoteErrorContext(name: "prod", host: "prod.example.com", user: "deploy", port: 2222, timeout: 15,
                                     path: "/srv/my site")

    func classify(_ stderr: String, _ status: Int32 = 255) -> RemoteError {
        SSHFailure.classify(stderr: stderr, exitStatus: status, context: context)
    }

    @Test func everyRow() {
        #expect(classify("ssh: Could not resolve hostname prod.example.com: nodename nor servname provided") == .unknownHost)
        #expect(classify("ssh: connect to host prod.example.com port 2222: Connection refused") == .refused)
        #expect(classify("ssh: connect to host h port 22: Operation timed out") == .timeout)
        #expect(classify("ssh: connect to host h port 22: Connection timed out") == .timeout)
        #expect(classify("ssh: connect to host h port 22: No route to host") == .noRoute)
        #expect(classify("ssh: connect to host h port 22: Network is unreachable") == .noRoute)
        #expect(classify("deploy@h: Permission denied (publickey,password).") == .signInRefused)
        #expect(classify("Received disconnect from h: Too many authentication failures") == .signInRefused)
        #expect(classify("Host key verification failed.") == .hostKeyNotTrusted)
        #expect(classify("subsystem request failed on channel 0\nConnection closed") == .noSFTP)
        #expect(classify("Load key \"/Users/u/.ssh/id_x\": invalid format") == .keyUnreadable("/Users/u/.ssh/id_x"))
        #expect(classify("Connection closed by 203.0.113.5 port 22") == .connectionLost)
        #expect(classify("client_loop: send disconnect: Broken pipe") == .connectionLost)
        #expect(classify("Timeout, server prod.example.com not responding.") == .connectionLost)
        #expect(classify("This service allows sftp connections only.", 1) == .noShell)
        #expect(classify("Couldn't stat remote file: No such file or directory", 1) == .notFound("/srv/my site"))
        #expect(classify("Can't change directory: \"/srv/x\" is not a directory", 1) == .notADirectory("/srv/my site"))
        #expect(classify("remote open(\"/srv/x\"): Permission denied", 1) == .permissionDenied("/srv/my site"))
        #expect(classify("Couldn't write to remote file: No space left on device", 1) == .noSpace("/srv/my site"))
        #expect(classify("Couldn't rename file: Failure", 1) == .failed("/srv/my site"))
        #expect(classify("kex_exchange_identification: read: Connection reset by peer") == .connectionLost)
        #expect(classify("mux_client_request_session: something odd") == .connection("mux_client_request_session: something odd"))
    }

    @Test func changedKeyBeatsEverything() {
        let stderr = "@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @\nHost key verification failed."
        if case .hostKeyChanged = classify(stderr) {} else { Issue.record("not a changed key") }
    }

    @Test func messagesCarryTheAppsData() {
        #expect(RemoteText.message(.notFound("/srv/my site"), context) == "/srv/my site isn't on the server any more.")
        #expect(RemoteText.message(.permissionDenied(""), context) == "Permission denied on the server: /srv/my site.")
        #expect(RemoteText.message(.refused, context) == "prod.example.com refused the connection on port 2222.")
        #expect(RemoteText.message(.timeout, context) == "prod.example.com didn't answer within 15 seconds.")
        #expect(RemoteText.message(.signInRefused, context) == "prod refused the sign-in for deploy.")
        #expect(RemoteText.message(.noSFTP, context) == "prod doesn't offer SFTP.")
        #expect(RemoteText.message(.connectionLost, context) == "The connection to prod was lost.")
        #expect(RemoteText.message(.noSpace("/srv/a.bin"), context) == "The server has no space left for a.bin.")
        #expect(RemoteText.message(.connection("odd"), context) == "Couldn't connect to prod.example.com: odd")
        #expect(RemoteText.message(.keyUnreadable(NSHomeDirectory() + "/.ssh/id"), context)
            == "The key file ~/.ssh/id can't be read.")
        #expect(RemoteText.message(.cancelled, context) == "Connection canceled")
    }
}
