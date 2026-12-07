package tailnetnode

import (
	"context"
	"crypto/tls"
	"errors"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"tailscale.com/tsnet"
)

// Nothing listens here, so a join can only time out. That is enough to watch
// what Start does before and around the join without a control plane.
const unreachableControlURL = "http://127.0.0.1:9"

// A misconfigured node should fail at startup with the missing piece named,
// not later as a join that never completes.
func TestStartRejectsIncompleteConfig(t *testing.T) {
	mint := func(context.Context) (string, error) { return "key", nil }
	complete := Config{Dir: t.TempDir(), Hostname: "laptop", ControlURL: unreachableControlURL, Mint: mint}
	for _, testCase := range []struct {
		name   string
		mutate func(*Config)
		want   string
	}{
		{"no state directory", func(c *Config) { c.Dir = "" }, "state directory"},
		{"no hostname", func(c *Config) { c.Hostname = " " }, "hostname"},
		{"no control URL", func(c *Config) { c.ControlURL = "" }, "control URL"},
		{"no minter", func(c *Config) { c.Mint = nil }, "minter"},
	} {
		t.Run(testCase.name, func(t *testing.T) {
			config := complete
			testCase.mutate(&config)
			_, err := Start(context.Background(), config)
			if err == nil || !strings.Contains(err.Error(), testCase.want) {
				t.Fatalf("expected an error naming the %s, got %v", testCase.want, err)
			}
		})
	}
}

// A node that has never logged in must get its key before tsnet starts, and
// must not burn a second one while that login is still in flight. A failed
// join then tears the node down instead of leaving it holding the key.
func TestStartMintsOnceForAFirstLogin(t *testing.T) {
	var mints atomic.Int32
	_, err := Start(context.Background(), Config{
		Dir:         t.TempDir(),
		Hostname:    "laptop",
		ControlURL:  unreachableControlURL,
		JoinTimeout: time.Second,
		Mint: func(context.Context) (string, error) {
			mints.Add(1)
			return "tskey-auth-test", nil
		},
	})
	if err == nil {
		t.Fatal("a join against an unreachable control plane must fail")
	}
	if got := mints.Load(); got != 1 {
		t.Errorf("a first login must mint exactly once, got %d", got)
	}
}

// gitd mints its own key on every start, because it can always reach the
// headscale API. A key it brings must be used as is, not replaced by a mint.
func TestStartUsesAKeyTheCallerAlreadyHas(t *testing.T) {
	var mints atomic.Int32
	_, err := Start(context.Background(), Config{
		Dir:         t.TempDir(),
		Hostname:    "gitd",
		ControlURL:  unreachableControlURL,
		AuthKey:     "tskey-auth-test",
		JoinTimeout: time.Second,
		Mint: func(context.Context) (string, error) {
			mints.Add(1)
			return "", errors.New("must not be called")
		},
	})
	if err == nil {
		t.Fatal("a join against an unreachable control plane must fail")
	}
	if got := mints.Load(); got != 0 {
		t.Errorf("a node handed a key must not mint another, got %d", got)
	}
}

// Without a key there is no way to join, so a failed mint has to stop startup
// at once, with the cause, rather than leave a node waiting for a login that
// never comes.
func TestStartFailsAtOnceWhenNoKeyCanBeMinted(t *testing.T) {
	started := time.Now()
	_, err := Start(context.Background(), Config{
		Dir:         t.TempDir(),
		Hostname:    "laptop",
		ControlURL:  unreachableControlURL,
		JoinTimeout: time.Minute,
		Mint: func(context.Context) (string, error) {
			return "", errors.New("hsproxy unreachable")
		},
	})
	if err == nil || !strings.Contains(err.Error(), "hsproxy unreachable") {
		t.Fatalf("expected the mint failure to fail Start, got %v", err)
	}
	if elapsed := time.Since(started); elapsed > 10*time.Second {
		t.Errorf("a failed mint must not wait out the join, took %v", elapsed)
	}
}

// A userspace node cannot read the host's resolvers. Accepting DNS from the
// control plane makes Tailscale try, and record the failure as health
// warnings. Turning that off must leave the hostname and control URL tsnet
// just applied, because the join depends on both.
func TestDeclineControlDNSTurnsOffCorpDNSOnly(t *testing.T) {
	server := &tsnet.Server{
		Dir:        t.TempDir(),
		Hostname:   "laptop",
		ControlURL: unreachableControlURL,
		Logf:       func(string, ...any) {},
	}
	if err := server.Start(); err != nil {
		t.Fatalf("start: %v", err)
	}
	t.Cleanup(func() { _ = server.Close() })

	client, err := server.LocalClient()
	if err != nil {
		t.Fatalf("local client: %v", err)
	}
	before, err := client.GetPrefs(context.Background())
	if err != nil {
		t.Fatalf("read prefs: %v", err)
	}
	if !before.CorpDNS {
		t.Fatal("a freshly started node accepts control DNS; the test cannot show it being turned off")
	}

	if err := declineControlDNS(context.Background(), server); err != nil {
		t.Fatalf("decline control DNS: %v", err)
	}

	after, err := client.GetPrefs(context.Background())
	if err != nil {
		t.Fatalf("read prefs after: %v", err)
	}
	if after.CorpDNS {
		t.Error("control DNS must be off")
	}
	if after.Hostname != before.Hostname || after.ControlURL != before.ControlURL {
		t.Errorf("hostname or control URL changed from %q %q to %q %q",
			before.Hostname, before.ControlURL, after.Hostname, after.ControlURL)
	}
}

// A device's control plane is only reachable through the shim, which needs
// the deployment CA and the device identity. A broken identity must fail
// before anything listens.
func TestStartDeviceRejectsAnUnusableCA(t *testing.T) {
	_, err := StartDevice(context.Background(), DeviceConfig{
		HeadscaleAddr:       "hs.example:443",
		HeadscaleServerName: "hs.example",
		CAPEM:               []byte("not a certificate"),
		ClientCertificate:   tls.Certificate{},
		Dir:                 t.TempDir(),
		Hostname:            "laptop",
	})
	if err == nil {
		t.Fatal("a CA that does not parse must be rejected")
	}
}
