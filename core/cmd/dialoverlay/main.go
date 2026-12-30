// Command dialoverlay adapts the pinned core without changing its checkout.
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	dir, err := filepath.Abs(os.Args[1])
	must(err)
	must(os.MkdirAll(dir, 0755))
	files := map[string]string{}
	patch := func(name string, changes ...[2]string) {
		path, err := filepath.Abs(name)
		must(err)
		raw, err := os.ReadFile(path)
		must(err)
		source := strings.ReplaceAll(string(raw), "\r\n", "\n")
		for _, c := range changes {
			count := 1
			if c[0] == "context.WithCancel(c.ctx)" {
				count = 4 // XHTTP request and packet writer lifetimes
			} else if c[0] == "err := c.getTransport()" {
				count = 3 // one session per stream-one, stream-up and packet-up dial
			}
			if strings.Count(source, c[0]) != count {
				panic(fmt.Sprintf("review core overlay for %s: expected %d occurrences of %q", name, count, c[0]))
			}
			source = strings.Replace(source, c[0], c[1], count)
		}
		files[path] = filepath.Join(dir, filepath.Base(path))
		must(os.WriteFile(files[path], []byte(source), 0644))
	}
	const begin = "remoteConn, err := retry(ctx,"
	const end = "\tif err != nil {\n\t\tnotifyDialFailure(metadata, rule, proxy, err)\n\t\treturn\n\t}\n\tlogMetadata(metadata, rule, remoteConn)"
	patch("Clash.Meta/tunnel/tunnel.go",
		[2]string{begin, "dialStart := time.Now()\n\t" + begin},
		[2]string{end, "\tif TCPDialFinished != nil { TCPDialFinished(metadata, proxy, remoteConn, err, dialStart) }\n" + end},
		[2]string{"func logMetadataErr(", "var TCPDialFinished func(*C.Metadata, C.Proxy, C.Conn, error, time.Time)\n\nfunc logMetadataErr("})
	// Keep the mapping at the adapter boundary. Each leg still uses Mihomo's
	// own dialer, TLS options, address and transport lifetime.
	patch("Clash.Meta/adapter/parser.go",
		[2]string{"outbound.NewVless(*vlessOption)", "outbound.NewVlessWithMapping(*vlessOption, mapping)"})
	const newVless = "func NewVless(option VlessOption) (*Vless, error) {"
	patch("Clash.Meta/adapter/outbound/vless.go",
		[2]string{newVless, newVless + `
	return NewVlessWithMapping(option, nil)
}

type TransportFactory = func(xhttp.DialRawFunc, xhttp.WrapTLSFunc, xhttp.DialQUICFunc, []string, time.Duration) http.RoundTripper
var XHTTPDialAddress = func(_ context.Context, addr string) string { return addr }
var CFTransports = func(map[string]any) [2]TransportFactory {
	return [2]TransportFactory{xhttp.NewTransport, xhttp.NewTransport}
}

func NewVlessWithMapping(option VlessOption, mapping map[string]any) (*Vless, error) {`},
		[2]string{"\t\t\t\t\treturn v.dialer.DialContext(ctx, \"tcp\", v.addr)", "\t\t\t\t\treturn v.dialer.DialContext(ctx, \"tcp\", XHTTPDialAddress(ctx, v.addr))"},
		[2]string{"return v.dialer.DialContext(ctx, \"tcp\", downloadAddr)", "return v.dialer.DialContext(ctx, \"tcp\", XHTTPDialAddress(ctx, downloadAddr))"},
		[2]string{"common.DialQuic(ctx, v.addr,", "common.DialQuic(ctx, XHTTPDialAddress(ctx, v.addr),"},
		[2]string{"common.DialQuic(ctx, downloadAddr,", "common.DialQuic(ctx, XHTTPDialAddress(ctx, downloadAddr),"},
		[2]string{"makeTransport := func() http.RoundTripper {\n\t\t\treturn xhttp.NewTransport(", `factories := CFTransports(mapping)
		makeTransport := func() http.RoundTripper {
			return factories[0](`},
		[2]string{"makeDownloadTransport = func() http.RoundTripper {\n\t\t\t\treturn xhttp.NewTransport(", `makeDownloadTransport = func() http.RoundTripper {
				return factories[1](`})
	// The connection outlives its dial context. Carry only the optional
	// observer into the long-lived requests, never the caller's deadline.
	patch("Clash.Meta/transport/xhttp/client.go",
		[2]string{"type Client struct {", "var CFRequestContext = func(parent, _ context.Context) context.Context { return parent }\n\ntype Client struct {"},
		[2]string{"err := c.getTransport()", "err := c.getTransport()\n\tsession := CFRequestContext(c.ctx, ctx)"},
		[2]string{"context.WithCancel(c.ctx)", "context.WithCancel(session)"})
	patch("hooks.go",
		[2]string{"import (", `import (
	"github.com/metacubex/mihomo/adapter/outbound"
	"github.com/metacubex/mihomo/transport/xhttp"`},
		[2]string{"func init() {", `func init() {
	outbound.XHTTPDialAddress = xhttpDialAddress
	outbound.CFTransports = cfTransports
	xhttp.CFRequestContext = cfRequestContext
	tunnel.TCPDialFinished = recordCFDial
	cfTimingEnabled = true`})
	data, err := json.Marshal(map[string]any{"Replace": files})
	must(err)
	must(os.WriteFile(filepath.Join(dir, "overlay.json"), data, 0644))
}
