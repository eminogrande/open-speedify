//go:build darwin

package main

import "testing"

func TestDHCPSummaryGateway(t *testing.T) {
	summary := `<dictionary> {
  IPv4 : <array> {
    0 : <dictionary> {
      Addresses : <array> { 0 : 10.143.203.217 }
      Router : 10.143.203.204
      RouterARPVerified : TRUE
    }
  }
}`
	if got := dhcpSummaryGateway(summary); got != "10.143.203.204" {
		t.Fatalf("expected phone gateway, got %q", got)
	}
	if got := dhcpSummaryGateway("<dictionary> { InterfaceType : Ethernet }"); got != "" {
		t.Fatalf("expected no gateway for inactive interface, got %q", got)
	}
	if got := dhcpSummaryGateway("Router : not-an-ip"); got != "" {
		t.Fatalf("expected invalid gateway to be ignored, got %q", got)
	}
}
