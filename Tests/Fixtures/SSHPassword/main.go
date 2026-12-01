// Loopback-only SSH server. The password is supplied by the test runner over stdin.
package main

import (
	"bufio"
	"crypto/ed25519"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"os"
	"time"

	"golang.org/x/crypto/ssh"
)

func main() {
	scanner := bufio.NewScanner(os.Stdin)
	if !scanner.Scan() || len(scanner.Bytes()) < 16 {
		panic("fixture needs a synthetic password")
	}
	secret := append([]byte(nil), scanner.Bytes()...)
	_, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		panic(err)
	}
	signer, err := ssh.NewSignerFromKey(key)
	if err != nil {
		panic(err)
	}
	c := &ssh.ServerConfig{PasswordCallback: func(conn ssh.ConnMetadata, password []byte) (*ssh.Permissions, error) {
		if conn.User() != "relay-fixture" || subtle.ConstantTimeCompare(password, secret) != 1 {
			return nil, fmt.Errorf("fixture authentication rejected")
		}
		return nil, nil
	}}
	c.AddHostKey(signer)
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		panic(err)
	}
	defer listener.Close()
	_ = listener.SetDeadline(time.Now().Add(12 * time.Second))
	_ = json.NewEncoder(os.Stdout).Encode(map[string]any{
		"port": listener.Addr().(*net.TCPAddr).Port,
		"pin":  base64.StdEncoding.EncodeToString(signer.PublicKey().Marshal()),
	})
	sock, err := listener.Accept()
	if err != nil {
		panic(err)
	}
	_ = sock.SetDeadline(time.Now().Add(12 * time.Second))
	defer sock.Close()
	conn, channels, requests, err := ssh.NewServerConn(sock, c)
	if err != nil {
		panic("fixture handshake failed")
	}
	defer conn.Close()
	go ssh.DiscardRequests(requests)
	for pending := range channels {
		if pending.ChannelType() != "session" {
			_ = pending.Reject(ssh.UnknownChannelType, "fixture permits only a session")
			continue
		}
		ch, reqs, err := pending.Accept()
		if err != nil {
			panic(err)
		}
		for req := range reqs {
			if req.Type != "exec" {
				_ = req.Reply(false, nil)
				continue
			}
			_ = req.Reply(true, nil)
			_, _ = io.WriteString(ch, "RD:FIXTURE\n")
			_, _ = ch.SendRequest("exit-status", false, ssh.Marshal(struct{ Status uint32 }{0}))
			_ = ch.Close()
			return
		}
	}
}
