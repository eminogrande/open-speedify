package main

import (
	"bytes"
	"testing"
)

func TestLinkModeRoundTrip(t *testing.T) {
	for _, standby := range []bool{false, true} {
		var buf bytes.Buffer
		if err := writeLinkMode(&buf, standby); err != nil {
			t.Fatal(err)
		}
		got, err := readLinkMode(&buf)
		if err != nil {
			t.Fatal(err)
		}
		if got != standby {
			t.Fatalf("expected standby=%v, got %v", standby, got)
		}
	}
	if _, err := readLinkMode(bytes.NewReader([]byte{99, 1})); err == nil {
		t.Fatal("expected invalid link mode to fail")
	}
}
