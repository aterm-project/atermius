package sshcore

import (
	"bufio"
	"strings"
	"testing"
)

func TestSCPHeader(t *testing.T) {
	for _, bad := range []string{"C0600 8 ../x\n", "D0700 0 x\n", "C0666 -1 x\n", "C0600 5 x", "C0600 123 y\n", "C0600 999999999999999999999 x\n", "C0600 0 " + strings.Repeat("x", 9000) + "\n"} {
		if _, err := scpSize(bufio.NewReader(strings.NewReader(bad)), "x"); err == nil {
			t.Fatal("accepted bad record")
		}
	}
	if n, err := scpSize(bufio.NewReader(strings.NewReader("C0644 1024 new file\n")), "new file"); err != nil || n != 1024 {
		t.Fatal(n, err)
	}
}
func TestSCPRemoteQuoting(t *testing.T) {
	for _, upload := range []bool{true, false} {
		cmd := scpCommand("/a'b;$(id)", upload, false)
		if !strings.Contains(cmd, "'/a'\\''b;$(id)'") {
			t.Fatal("path was not literal")
		}
		if upload && !strings.Contains(cmd, "ln -T --") {
			t.Fatal("exclusive publish missing")
		}
	}
}
