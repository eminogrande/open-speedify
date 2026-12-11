package main

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net"
)

const (
	protocolName    = "open-speedify/1"
	helloSize       = 16 + 1 + sha256.Size
	controlLinkMode = 1
	tunnelMTU       = 1150
	maxPacketSize   = 1400
)

type hello struct {
	Session [16]byte
	Link    byte
	Token   [sha256.Size]byte
}

func newSession() ([16]byte, error) {
	var id [16]byte
	_, err := rand.Read(id[:])
	return id, err
}

func tokenHash(token string) [sha256.Size]byte {
	return sha256.Sum256([]byte(token))
}

func (h hello) writeTo(w io.Writer) error {
	var b [helloSize]byte
	copy(b[:16], h.Session[:])
	b[16] = h.Link
	copy(b[17:], h.Token[:])
	_, err := w.Write(b[:])
	return err
}

func readHello(r io.Reader) (hello, error) {
	var h hello
	var b [helloSize]byte
	if _, err := io.ReadFull(r, b[:]); err != nil {
		return h, err
	}
	copy(h.Session[:], b[:16])
	h.Link = b[16]
	copy(h.Token[:], b[17:])
	return h, nil
}

func (h hello) authorized(want [sha256.Size]byte) bool {
	return subtle.ConstantTimeCompare(h.Token[:], want[:]) == 1
}

// writeLinkMode marks a connected link as active or standby. Standby links stay
// connected and measured, but neither endpoint schedules tunnel packets on them.
func writeLinkMode(w io.Writer, standby bool) error {
	enabled := byte(0)
	if standby {
		enabled = 1
	}
	_, err := w.Write([]byte{controlLinkMode, enabled})
	return err
}

func readLinkMode(r io.Reader) (bool, error) {
	var b [2]byte
	if _, err := io.ReadFull(r, b[:]); err != nil {
		return false, err
	}
	if b[0] != controlLinkMode || b[1] > 1 {
		return false, errors.New("invalid link mode message")
	}
	return b[1] == 1, nil
}

func writeHelloReply(w io.Writer, ip net.IP, err error) error {
	status := byte(0)
	if err != nil {
		status = 1
	}
	reply := []byte{status, 0, 0, 0, 0}
	if ip != nil {
		copy(reply[1:], ip.To4())
	}
	_, writeErr := w.Write(reply)
	return writeErr
}

func readHelloReply(r io.Reader) (net.IP, error) {
	var reply [5]byte
	if _, err := io.ReadFull(r, reply[:]); err != nil {
		return nil, err
	}
	if reply[0] != 0 {
		return nil, errors.New("relay rejected link (check token and duplicate link IDs)")
	}
	ip := net.IPv4(reply[1], reply[2], reply[3], reply[4])
	if ip.IsUnspecified() {
		return nil, fmt.Errorf("relay returned invalid tunnel address %v", ip)
	}
	return ip, nil
}

func encodeFrame(seq uint64, packet []byte) []byte {
	frame := make([]byte, 8+len(packet))
	binary.BigEndian.PutUint64(frame, seq)
	copy(frame[8:], packet)
	return frame
}
