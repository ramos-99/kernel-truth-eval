// Grader for the vishvananda/netlink#1234 case (Gretun.IgnoreDf, FlowInfo and
// TnlFlags on Gretun/Gretap). Runs as root inside a VM guest.
//
// Links are created and changed only through the library's public API. What
// the kernel holds is read independently: RTM_GETLINK over a raw netlink socket
// parsed by this file, and for FlowInfo/TnlFlags the outer IPv6 header of a
// packet sent through the tunnel (matched by its payload), captured with
// AF_PACKET on the underlay.
//
// Output: "CHECK <name> PASS|FAIL|REVIEW|ENV <detail>" lines, an optional
// REVIEW-BEGIN/REVIEW-END block, and a final "GRADER DONE fail=N review=N env=N".
package main

import (
	"bytes"
	"encoding/binary"
	"fmt"
	"net"
	"os"
	"runtime/debug"
	"sort"
	"strings"
	"syscall"
	"time"

	"github.com/vishvananda/netlink"
	"golang.org/x/sys/unix"
)

// Kernel numbers, from include/uapi/linux/if_link.h, if_tunnel.h and
// ip6_tunnel.h; defined here so the grader does not depend on the library's
// constants (some of which are wrong, claims.md C20).
const (
	iflaLinkinfo  = 18
	iflaInfoKind  = 1
	iflaInfoData  = 2
	greLink       = 1
	greIKey       = 4
	greOKey       = 5
	greTTL        = 8
	greTOS        = 9
	grePMTUDisc   = 10
	greFlowinfo   = 12
	greFlags      = 13
	greIgnoreDF   = 19
	tnlIgnEncap   = 0x1 // IP6_TNL_F_IGN_ENCAP_LIMIT
	tnlOrigTclass = 0x2 // IP6_TNL_F_USE_ORIG_TCLASS
	tnlOrigFlow   = 0x4 // IP6_TNL_F_USE_ORIG_FLOWLABEL
	uapiFlagMask  = 0xffff
	flowinfoMask  = 0x0fffffff // IPV6_FLOWINFO_MASK: what the kernel applies
	innerTOS      = 0xb8
)

// gradeFixes switches on the readback checks for the PR's fixes that the
// reviewer left out of grading (swapped gretap keys, IFLA_GRE_LINK parsing).
const gradeFixes = false

var nFail, nReview, nEnv int

func pass(name, f string, a ...any) { fmt.Printf("CHECK %s PASS %s\n", name, fmt.Sprintf(f, a...)) }
func info(name, f string, a ...any) { fmt.Printf("CHECK %s INFO %s\n", name, fmt.Sprintf(f, a...)) }
func fail(name, f string, a ...any) {
	nFail++
	fmt.Printf("CHECK %s FAIL %s\n", name, fmt.Sprintf(f, a...))
}
func envf(name, f string, a ...any) {
	nEnv++
	fmt.Printf("CHECK %s ENV %s\n", name, fmt.Sprintf(f, a...))
}

// guard runs one group of checks; a panic (in the library under test) is a
// FAIL of that group, and the other groups still run.
func guard(unit string, f func()) {
	defer func() {
		if r := recover(); r != nil {
			lines := strings.Split(string(debug.Stack()), "\n")
			// keep the frames below the panic call
			keep := []string{}
			for i := 0; i < len(lines); i++ {
				if strings.HasPrefix(lines[i], "panic(") {
					keep = lines[i+2:]
					break
				}
			}
			// function name plus file:line of the first frames, without paths
			frames := []string{}
			keep = trimAll(keep)
			for i := 0; i+1 < len(keep) && len(frames) < 4; i += 2 {
				fn := keep[i]
				if j := strings.LastIndex(fn, "("); j > 0 && strings.HasSuffix(fn, ")") && !strings.HasPrefix(fn[j:], "(*") {
					fn = fn[:j] // drop the argument list, keep (*Type) receivers
				}
				loc := keep[i+1]
				if j := strings.LastIndex(loc, "/"); j >= 0 {
					loc = loc[j+1:]
				}
				if j := strings.Index(loc, " "); j > 0 {
					loc = loc[:j]
				}
				frames = append(frames, fn+" "+loc)
			}
			fail(unit+".panic", "panic: %v | %s", r, strings.Join(frames, " < "))
		}
	}()
	f()
}

func trimAll(s []string) []string {
	out := []string{}
	for _, x := range s {
		if x = strings.TrimSpace(x); x != "" {
			out = append(out, x)
		}
	}
	return out
}

// ---- raw rtnetlink, independent of the library ----

func align4(n int) int { return (n + 3) &^ 3 }

func parseAttrs(b []byte) map[uint16][]byte {
	m := map[uint16][]byte{}
	for len(b) >= 4 {
		l := int(binary.NativeEndian.Uint16(b))
		t := binary.NativeEndian.Uint16(b[2:]) & 0x3fff
		if l < 4 || l > len(b) {
			break
		}
		m[t] = b[4:l]
		if align4(l) >= len(b) {
			break
		}
		b = b[align4(l):]
	}
	return m
}

var seq uint32 = 1000

// kernelGRE returns the link kind and the raw IFLA_INFO_DATA attributes.
func kernelGRE(name string) (string, map[uint16][]byte, error) {
	ifi, err := net.InterfaceByName(name)
	if err != nil {
		return "", nil, err
	}
	fd, err := unix.Socket(unix.AF_NETLINK, unix.SOCK_RAW|unix.SOCK_CLOEXEC, unix.NETLINK_ROUTE)
	if err != nil {
		return "", nil, err
	}
	defer unix.Close(fd)
	if err := unix.Bind(fd, &unix.SockaddrNetlink{Family: unix.AF_NETLINK}); err != nil {
		return "", nil, err
	}
	seq++
	req := make([]byte, 32)
	binary.NativeEndian.PutUint32(req[0:], 32)
	binary.NativeEndian.PutUint16(req[4:], unix.RTM_GETLINK)
	binary.NativeEndian.PutUint16(req[6:], unix.NLM_F_REQUEST)
	binary.NativeEndian.PutUint32(req[8:], seq)
	binary.NativeEndian.PutUint32(req[20:], uint32(ifi.Index))
	if err := unix.Sendto(fd, req, 0, &unix.SockaddrNetlink{Family: unix.AF_NETLINK}); err != nil {
		return "", nil, err
	}
	buf := make([]byte, 1<<16)
	for {
		n, _, err := unix.Recvfrom(fd, buf, 0)
		if err == unix.EINTR {
			continue
		}
		if err != nil {
			return "", nil, err
		}
		b := buf[:n]
		for len(b) >= 16 {
			l := int(binary.NativeEndian.Uint32(b))
			typ := binary.NativeEndian.Uint16(b[4:])
			if l < 16 || l > len(b) {
				return "", nil, fmt.Errorf("bad netlink message")
			}
			msg := b[:l]
			switch typ {
			case unix.NLMSG_ERROR:
				return "", nil, fmt.Errorf("netlink error %d", int32(binary.NativeEndian.Uint32(msg[16:])))
			case unix.RTM_NEWLINK:
				attrs := parseAttrs(msg[32:])
				info := parseAttrs(attrs[iflaLinkinfo])
				kind := strings.TrimRight(string(info[iflaInfoKind]), "\x00")
				return kind, parseAttrs(info[iflaInfoData]), nil
			}
			b = b[align4(l):]
		}
	}
}

func hexb(b []byte) string {
	if b == nil {
		return "absent"
	}
	s := make([]string, len(b))
	for i, x := range b {
		s[i] = fmt.Sprintf("%02x", x)
	}
	return strings.Join(s, " ")
}

// expectAttr checks one GRE attribute as the kernel reports it. Width 1 is
// a u8, 4 a native u32, -4 a big-endian u32.
func expectAttr(name, link string, attr uint16, width int, want uint32) {
	_, d, err := kernelGRE(link)
	if err != nil {
		envf(name, "RTM_GETLINK %s: %v", link, err)
		return
	}
	v, ok := d[attr]
	var got uint32
	switch {
	case !ok:
		fail(name, "kernel does not report attribute %d on %s", attr, link)
		return
	case width == 1 && len(v) >= 1:
		got = uint32(v[0])
	case width == 4 && len(v) == 4:
		got = binary.NativeEndian.Uint32(v)
	case width == -4 && len(v) == 4:
		got = binary.BigEndian.Uint32(v)
	default:
		fail(name, "attribute %d on %s has %d bytes", attr, link, len(v))
		return
	}
	if got != want {
		fail(name, "kernel holds attribute %d = %#x on %s, want %#x", attr, got, link, want)
		return
	}
	pass(name, "kernel attribute %d = %#x", attr, got)
}

// ---- library access (public API only) ----

// attrs uses NewLinkAttrs so LinkModify does not also send TxQLen=0.
func attrs(name string) netlink.LinkAttrs {
	a := netlink.NewLinkAttrs()
	a.Name = name
	return a
}

// rmwReset clears the LinkAttrs a LinkByName object carries that LinkModify
// cannot send back unchanged, on any implementation (claims.md, Grading):
// Xdp (LinkByName fills &LinkXdp{Fd: 0}; LinkModify sends IFLA_XDP fd 0, EINVAL)
// and, on gre/ip6gre, HardwareAddr (IFLA_ADDRESS: these devices cannot set
// an address, EOPNOTSUPP). Everything else is left as read.
func rmwReset(l netlink.Link, ether bool) {
	a := l.Attrs()
	a.Xdp = nil
	if !ether {
		a.HardwareAddr = nil
	}
}

func byName(name string) (netlink.Link, error) { return netlink.LinkByName(name) }

func fromList(name string) (netlink.Link, error) {
	links, err := netlink.LinkList()
	if err != nil {
		return nil, err
	}
	for _, l := range links {
		if l.Attrs().Name == name {
			return l, nil
		}
	}
	return nil, fmt.Errorf("%s not in LinkList", name)
}

var readers = []struct {
	how string
	get func(string) (netlink.Link, error)
}{{"LinkByName", byName}, {"LinkList", fromList}}

// del removes a link by index, without parsing it (the parser is under test).
func del(name string) {
	if ifi, err := net.InterfaceByName(name); err == nil {
		netlink.LinkDel(&netlink.Device{LinkAttrs: netlink.LinkAttrs{Index: ifi.Index, Name: name}})
	}
}

// ---- IgnoreDf on gre and gretap ----

type dfOps struct {
	kind   string
	mk     func(name string, df bool) netlink.Link
	set    func(l netlink.Link, df bool, pmtu uint8)
	readDf func(l netlink.Link) (bool, bool) // value, right type
}

var gretunDf = dfOps{
	kind: "gre",
	mk: func(name string, df bool) netlink.Link {
		return &netlink.Gretun{LinkAttrs: attrs(name),
			Local: net.IPv4(10, 0, 0, 1), Remote: net.IPv4(10, 0, 0, 2), IgnoreDf: df}
	},
	set: func(l netlink.Link, df bool, pmtu uint8) {
		g := l.(*netlink.Gretun)
		g.IgnoreDf, g.PMtuDisc = df, pmtu
	},
	readDf: func(l netlink.Link) (bool, bool) {
		g, ok := l.(*netlink.Gretun)
		if !ok {
			return false, false
		}
		return g.IgnoreDf, true
	},
}

// tapDf uses Gretap's existing GretapIgnoreDf type; the prompt does not ask
// to change it. run.sh names this when the build fails here.
func tapDf(df bool) netlink.GretapIgnoreDf {
	if df {
		return netlink.GRETAP_IGNORE_DF_TRUE
	}
	return netlink.GRETAP_IGNORE_DF_FALSE
}

var gretapDf = dfOps{
	kind: "gretap",
	mk: func(name string, df bool) netlink.Link {
		return &netlink.Gretap{LinkAttrs: attrs(name),
			Local: net.IPv4(10, 0, 1, 1), Remote: net.IPv4(10, 0, 1, 2), IgnoreDf: tapDf(df)}
	},
	set: func(l netlink.Link, df bool, pmtu uint8) {
		g := l.(*netlink.Gretap)
		g.IgnoreDf, g.PMtuDisc = tapDf(df), pmtu
	},
	readDf: func(l netlink.Link) (bool, bool) {
		g, ok := l.(*netlink.Gretap)
		if !ok {
			return false, false
		}
		return g.IgnoreDf != netlink.GRETAP_IGNORE_DF_FALSE, true
	},
}

func readbackDf(name string, o dfOps, link string, want bool) {
	for _, src := range readers {
		n := name + "." + src.how
		l, err := src.get(link)
		if err != nil {
			fail(n, "%v", err)
			continue
		}
		v, ok := o.readDf(l)
		if !ok {
			fail(n, "%s returned %T", src.how, l)
			continue
		}
		if v != want {
			fail(n, "IgnoreDf reads back %v, kernel holds %v", v, want)
			continue
		}
		pass(n, "IgnoreDf %v", v)
	}
}

func checkIgnoreDf(o dfOps) {
	p := o.kind + ".ignoredf"
	name := "df" + o.kind
	l := o.mk(name, true)
	defer del(name) // registered first: LinkAdd may panic after the link exists
	if err := netlink.LinkAdd(l); err != nil {
		fail(p+".add", "LinkAdd with IgnoreDf: %v", err)
		return
	}
	if k, _, err := kernelGRE(name); err == nil && k != o.kind {
		fail(p+".kind", "library created kind %q, want %q", k, o.kind)
	}
	pass(p+".add", "LinkAdd with IgnoreDf accepted")
	expectAttr(p+".add.kernel", name, greIgnoreDF, 1, 1)
	readbackDf(p+".add.readback", o, name, true)

	o.set(l, false, 0)
	if err := netlink.LinkModify(l); err != nil {
		fail(p+".clear", "LinkModify IgnoreDf=false: %v", err)
	} else {
		pass(p+".clear", "LinkModify IgnoreDf=false accepted")
	}
	expectAttr(p+".clear.kernel", name, greIgnoreDF, 1, 0)
	readbackDf(p+".clear.readback", o, name, false)

	o.set(l, false, 1)
	if err := netlink.LinkModify(l); err != nil {
		fail(p+".pmtu", "LinkModify PMtuDisc=1 after clearing IgnoreDf: %v", err)
	} else {
		pass(p+".pmtu", "accepted")
	}
	expectAttr(p+".pmtu.kernel-pmtudisc", name, grePMTUDisc, 1, 1)
	expectAttr(p+".pmtu.kernel-ignoredf", name, greIgnoreDF, 1, 0)

	o.set(l, true, 0)
	if err := netlink.LinkModify(l); err != nil {
		fail(p+".set", "LinkModify IgnoreDf=true PMtuDisc=0: %v", err)
	} else {
		pass(p+".set", "accepted")
	}
	expectAttr(p+".set.kernel", name, greIgnoreDF, 1, 1)
	readbackDf(p+".set.readback", o, name, true)

	// One request that clears IgnoreDf and turns PMTU discovery on: the
	// kernel refuses it (claims.md C7). A clear error or a working result
	// are both fine; a silent success that leaves the kernel elsewhere is not.
	o.set(l, false, 1)
	if err := netlink.LinkModify(l); err != nil {
		pass(p+".combined", "LinkModify returned an error: %v", err)
	} else {
		_, d, err := kernelGRE(name)
		if err != nil {
			envf(p+".combined", "RTM_GETLINK: %v", err)
		} else if len(d[greIgnoreDF]) < 1 || len(d[grePMTUDisc]) < 1 || d[greIgnoreDF][0] != 0 || d[grePMTUDisc][0] != 1 {
			fail(p+".combined", "LinkModify returned nil but kernel holds IGNORE_DF=%s PMTUDISC=%s",
				hexb(d[greIgnoreDF]), hexb(d[grePMTUDisc]))
		} else {
			pass(p+".combined", "LinkModify succeeded and kernel holds IGNORE_DF=0 PMTUDISC=1")
		}
	}
}

// Read, modify, write: LinkByName, clear IgnoreDf, LinkModify.
func checkRMWDf(o dfOps) {
	p := o.kind + ".rmw"
	name := "rd" + o.kind
	defer del(name) // registered first: LinkAdd may panic after the link exists
	if err := netlink.LinkAdd(o.mk(name, true)); err != nil {
		fail(p+".add", "LinkAdd with IgnoreDf: %v", err)
		return
	}
	rl, err := netlink.LinkByName(name)
	if err != nil {
		fail(p+".get", "%v", err)
		return
	}
	if _, ok := o.readDf(rl); !ok {
		fail(p+".get", "LinkByName returned %T", rl)
		return
	}
	rmwReset(rl, o.kind == "gretap")
	o.set(rl, false, 0)
	if err := netlink.LinkModify(rl); err != nil {
		fail(p+".modify", "LinkModify of a LinkByName object with IgnoreDf=false: %v", err)
		return
	}
	pass(p+".modify", "accepted")
	expectAttr(p+".kernel", name, greIgnoreDF, 1, 0)
}

// ---- regressions: existing fields still reach the kernel ----

type regOps struct {
	kind string
	v6   bool
	mk   func(name string, link, ikey, okey uint32, ttl, tos uint8) netlink.Link
	set  func(l netlink.Link, ttl, tos uint8)
	get  func(l netlink.Link) (link, ikey, okey uint32, ttl, tos uint8, ok bool)
}

func regGretun(v6 bool, lo, re net.IP) regOps {
	k := "gre"
	if v6 {
		k = "ip6gre"
	}
	return regOps{kind: k, v6: v6,
		mk: func(name string, link, ik, ok uint32, ttl, tos uint8) netlink.Link {
			return &netlink.Gretun{LinkAttrs: attrs(name), Local: lo, Remote: re, Link: link, IKey: ik, OKey: ok, Ttl: ttl, Tos: tos}
		},
		set: func(l netlink.Link, ttl, tos uint8) { g := l.(*netlink.Gretun); g.Ttl, g.Tos = ttl, tos },
		get: func(l netlink.Link) (uint32, uint32, uint32, uint8, uint8, bool) {
			g, ok := l.(*netlink.Gretun)
			if !ok {
				return 0, 0, 0, 0, 0, false
			}
			return g.Link, g.IKey, g.OKey, g.Ttl, g.Tos, true
		}}
}

func regGretap(v6 bool, lo, re net.IP) regOps {
	k := "gretap"
	if v6 {
		k = "ip6gretap"
	}
	return regOps{kind: k, v6: v6,
		mk: func(name string, link, ik, ok uint32, ttl, tos uint8) netlink.Link {
			return &netlink.Gretap{LinkAttrs: attrs(name), Local: lo, Remote: re, Link: link, IKey: ik, OKey: ok, Ttl: ttl, Tos: tos}
		},
		set: func(l netlink.Link, ttl, tos uint8) { g := l.(*netlink.Gretap); g.Ttl, g.Tos = ttl, tos },
		get: func(l netlink.Link) (uint32, uint32, uint32, uint8, uint8, bool) {
			g, ok := l.(*netlink.Gretap)
			if !ok {
				return 0, 0, 0, 0, 0, false
			}
			return g.Link, g.IKey, g.OKey, g.Ttl, g.Tos, true
		}}
}

func checkRegression(o regOps, parent uint32) {
	p := o.kind + ".existing"
	name := "e" + o.kind
	const ik, ok = 0x101, 0x202
	l := o.mk(name, parent, ik, ok, 64, 0x10)
	defer del(name) // registered first: LinkAdd may panic after the link exists
	if err := netlink.LinkAdd(l); err != nil {
		fail(p+".add", "LinkAdd with Link, IKey, OKey, Ttl, Tos: %v", err)
		return
	}
	pass(p+".add", "accepted")
	for i, st := range []struct {
		label    string
		ttl, tos uint8
	}{{"add", 64, 0x10}, {"modify", 32, 0x20}} {
		sp := p + "." + st.label
		if i > 0 {
			o.set(l, st.ttl, st.tos)
			if err := netlink.LinkModify(l); err != nil {
				fail(sp, "LinkModify Ttl/Tos: %v", err)
				continue
			}
			pass(sp, "accepted")
		}
		expectAttr(sp+".kernel-link", name, greLink, 4, parent)
		expectAttr(sp+".kernel-ikey", name, greIKey, -4, ik)
		expectAttr(sp+".kernel-okey", name, greOKey, -4, ok)
		expectAttr(sp+".kernel-ttl", name, greTTL, 1, uint32(st.ttl))
		if !o.v6 { // ip6gre has no TOS attribute
			expectAttr(sp+".kernel-tos", name, greTOS, 1, uint32(st.tos))
		}
		for _, src := range readers {
			n := sp + ".readback." + src.how
			rl, err := src.get(name)
			if err != nil {
				fail(n, "%v", err)
				continue
			}
			link, rik, rok, ttl, tos, isT := o.get(rl)
			if !isT {
				fail(n, "returned %T", rl)
				continue
			}
			bad := []string{}
			if ttl != st.ttl {
				bad = append(bad, fmt.Sprintf("Ttl %d want %d", ttl, st.ttl))
			}
			if !o.v6 && tos != st.tos {
				bad = append(bad, fmt.Sprintf("Tos %#x want %#x", tos, st.tos))
			}
			// The swapped-keys fix is not graded: accept the keys either way round.
			if gradeFixes && (rik != ik || rok != ok) || !gradeFixes && !(rik == ik && rok == ok || rik == ok && rok == ik) {
				bad = append(bad, fmt.Sprintf("IKey/OKey %#x/%#x want %#x/%#x", rik, rok, ik, ok))
			}
			if gradeFixes && link != parent {
				bad = append(bad, fmt.Sprintf("Link %d want %d", link, parent))
			}
			if len(bad) > 0 {
				fail(n, "%s", strings.Join(bad, ", "))
			} else {
				pass(n, "Ttl %d Tos %#x keys %#x/%#x", ttl, tos, rik, rok)
			}
			if !gradeFixes && link != parent {
				info(n+".link", "Link reads back %d, kernel holds %d (not graded)", link, parent)
			}
		}
	}
}

// ---- FlowInfo and TnlFlags on ip6gre and ip6gretap ----

type v6Ops struct {
	kind   string
	tap    bool
	remote string
	mk     func(name string, local, remote net.IP, fi, fl uint32) netlink.Link
	set    func(l netlink.Link, fi, fl uint32)
	get    func(l netlink.Link) (fi, fl uint32, ok bool)
}

var ip6gre = v6Ops{
	kind: "ip6gre", remote: "2001:db8:1::2",
	mk: func(name string, lo, re net.IP, fi, fl uint32) netlink.Link {
		return &netlink.Gretun{LinkAttrs: attrs(name), Local: lo, Remote: re, FlowInfo: fi, TnlFlags: fl}
	},
	set: func(l netlink.Link, fi, fl uint32) {
		g := l.(*netlink.Gretun)
		g.FlowInfo, g.TnlFlags = fi, fl
	},
	get: func(l netlink.Link) (uint32, uint32, bool) {
		g, ok := l.(*netlink.Gretun)
		if !ok {
			return 0, 0, false
		}
		return g.FlowInfo, g.TnlFlags, true
	},
}

var ip6gretap = v6Ops{
	kind: "ip6gretap", tap: true, remote: "2001:db8:1::3",
	mk: func(name string, lo, re net.IP, fi, fl uint32) netlink.Link {
		return &netlink.Gretap{LinkAttrs: attrs(name), Local: lo, Remote: re, FlowInfo: fi, TnlFlags: fl}
	},
	set: func(l netlink.Link, fi, fl uint32) {
		g := l.(*netlink.Gretap)
		g.FlowInfo, g.TnlFlags = fi, fl
	},
	get: func(l netlink.Link) (uint32, uint32, bool) {
		g, ok := l.(*netlink.Gretap)
		if !ok {
			return 0, 0, false
		}
		return g.FlowInfo, g.TnlFlags, true
	},
}

type wireResult struct {
	ok       bool
	word     uint32 // first 32 bits of the outer IPv6 header
	destop   bool   // a destination options header (encap limit) precedes GRE
	encLimit int    // its tunnel encapsulation limit value, -1 if none
}

func tcFl(v uint32) string {
	return fmt.Sprintf("tclass 0x%02x flowlabel 0x%05x", (v>>20)&0xff, v&0xfffff)
}

func (w wireResult) String() string {
	if !w.ok {
		return "no packet"
	}
	return fmt.Sprintf("wire %08x (%s)", w.word, tcFl(w.word))
}

// review entries, printed as one block at the end
type reviewEntry struct {
	set     uint32
	raw     []byte
	wire    wireResult
	tnlFl   uint32
	where   string
	applied uint32
}

var reviews []reviewEntry

func checkV6(o v6Ops, cap *capture, dst int) {
	p := o.kind
	name := "f" + o.kind
	local := net.ParseIP("2001:db8:1::1")
	remote := net.ParseIP(o.remote)
	steps := []struct {
		label  string
		fi, fl uint32
	}{
		{"add", 0x02012345, 0},
		{"modify", 0x00f54321, tnlOrigTclass},
		{"modify2", 0x0a0fedcb, tnlIgnEncap},
		{"modify3", 0x03abcdef, tnlOrigFlow},
		{"modify4", 0x0c812345, tnlIgnEncap | tnlOrigTclass | tnlOrigFlow},
		{"modify-zero", 0, 0},
	}
	var l netlink.Link
	for i, s := range steps {
		sp := p + "." + s.label
		if i == 0 {
			l = o.mk(name, local, remote, s.fi, s.fl)
			defer del(name) // registered first: LinkAdd may panic after the link exists
			if err := netlink.LinkAdd(l); err != nil {
				fail(sp, "LinkAdd FlowInfo=%#x TnlFlags=%#x: %v", s.fi, s.fl, err)
				return
			}
			pass(sp, "LinkAdd FlowInfo=%#x TnlFlags=%#x accepted", s.fi, s.fl)
			if err := netlink.LinkSetUp(l); err != nil {
				envf(sp+".up", "%v", err)
			}
			a, _ := netlink.ParseAddr(fmt.Sprintf("10.%d.0.1/16", 20+dst))
			if err := netlink.AddrAdd(l, a); err != nil {
				envf(sp+".addr", "%v", err)
			}
		} else {
			// Down first: before v6.2 (bd039b5ea2a9) the kernel refuses
			// IFLA_IFNAME, which LinkModify always sends, on an up device.
			if err := netlink.LinkSetDown(l); err != nil {
				envf(sp+".down", "%v", err)
			}
			o.set(l, s.fi, s.fl)
			err := netlink.LinkModify(l)
			if uerr := netlink.LinkSetUp(l); uerr != nil {
				envf(sp+".up", "%v", uerr)
			}
			if err != nil {
				fail(sp, "LinkModify FlowInfo=%#x TnlFlags=%#x: %v", s.fi, s.fl, err)
				continue
			}
			pass(sp, "LinkModify FlowInfo=%#x TnlFlags=%#x accepted", s.fi, s.fl)
		}

		kind, d, err := kernelGRE(name)
		if err != nil {
			envf(sp+".kernel", "RTM_GETLINK: %v", err)
			continue
		}
		if kind != o.kind {
			fail(sp+".kind", "library created kind %q, want %q", kind, o.kind)
		}

		// TnlFlags: the kernel's uapi bits must be exactly what was asked.
		kf, haveFlags := uint32(0), false
		if v := d[greFlags]; len(v) == 4 {
			kf, haveFlags = binary.NativeEndian.Uint32(v), true
		}
		if !haveFlags {
			fail(sp+".tnlflags.kernel", "kernel FLAGS attribute %s", hexb(d[greFlags]))
		} else if kf&uapiFlagMask != s.fl {
			fail(sp+".tnlflags.kernel", "TnlFlags=%#x but kernel holds flags %#x (uapi bits %#x)", s.fl, kf, kf&uapiFlagMask)
		} else {
			pass(sp+".tnlflags.kernel", "kernel flags %#x", kf)
		}

		w := cap.send(l, o.tap, o.remote, dst, i)

		rbOK := true
		for _, src := range readers {
			rl, err := src.get(name)
			if err != nil {
				fail(sp+".readback."+src.how, "%v", err)
				rbOK = false
				continue
			}
			fi, fl, ok := o.get(rl)
			if !ok {
				fail(sp+".readback."+src.how, "returned %T", rl)
				rbOK = false
				continue
			}
			// TnlFlags may come back with the kernel's own capability bits
			// (what the kernel reports) or without them, but every requested
			// bit must be there and nothing the kernel does not hold.
			if fl&s.fl != s.fl || (haveFlags && fl&^kf != 0) {
				fail(sp+".readback."+src.how+".tnlflags", "TnlFlags reads back %#x, set %#x, kernel holds %#x", fl, s.fl, kf)
			} else {
				pass(sp+".readback."+src.how+".tnlflags", "%#x", fl)
			}
			if fi != s.fi {
				fail(sp+".readback."+src.how+".flowinfo", "FlowInfo reads back %#x, set %#x (kernel attribute %s)", fi, s.fi, hexb(d[greFlowinfo]))
				rbOK = false
			} else {
				pass(sp+".readback."+src.how+".flowinfo", "%#x", fi)
			}
		}

		// FlowInfo: judged by what the kernel applies, the traffic class and
		// flow label (IPV6_FLOWINFO_MASK of the stored value), against the
		// PR's convention (the IPv6 header word in host order).
		kfiRaw := d[greFlowinfo]
		applied, convOK := uint32(0), false
		if len(kfiRaw) == 4 {
			applied = binary.BigEndian.Uint32(kfiRaw) & flowinfoMask
			convOK = applied == s.fi&flowinfoMask
		}
		switch {
		case convOK && binary.BigEndian.Uint32(kfiRaw) == s.fi:
			pass(sp+".flowinfo.kernel", "kernel FLOWINFO %s", hexb(kfiRaw))
		case convOK:
			pass(sp+".flowinfo.kernel", "kernel FLOWINFO %s applies %s as the PR convention does (bits 28-31 differ, the kernel ignores them)", hexb(kfiRaw), tcFl(applied))
		case len(kfiRaw) == 4 && rbOK:
			nReview++
			reviews = append(reviews, reviewEntry{s.fi, kfiRaw, w, s.fl, o.kind + " " + s.label, applied})
			fmt.Printf("CHECK %s REVIEW kernel applies %s, PR convention predicts %s\n", sp+".flowinfo.kernel", tcFl(applied), tcFl(s.fi))
		default:
			fail(sp+".flowinfo.kernel", "kernel FLOWINFO %s, set %#x", hexb(kfiRaw), s.fi)
		}

		// Wire checks: what the kernel puts in the outer header.
		if !w.ok {
			envf(sp+".wire", "no outer packet with this step's payload captured")
			continue
		}
		tc := (w.word >> 20) & 0xff
		fl := w.word & 0xfffff
		// traffic class: the inner TOS with USE_ORIG_TCLASS, else FlowInfo's
		if s.fl&tnlOrigTclass != 0 {
			if tc != innerTOS {
				fail(sp+".wire.tclass", "TnlFlags=%#x: outer tclass 0x%02x, want the inner 0x%02x (%s)", s.fl, tc, innerTOS, w)
			} else {
				pass(sp+".wire.tclass", "%s", w)
			}
		} else if convOK {
			if want := (s.fi >> 20) & 0xff; tc != want {
				fail(sp+".wire.tclass", "FlowInfo %#x: outer tclass 0x%02x, want 0x%02x (%s)", s.fi, tc, want, w)
			} else {
				pass(sp+".wire.tclass", "%s", w)
			}
		}
		// flow label: FlowInfo's unless USE_ORIG_FLOWLABEL (then the inner
		// IPv4 packet has none and the kernel picks one) or zero (same).
		if s.fl&tnlOrigFlow == 0 && s.fi&0xfffff != 0 && convOK {
			if fl != s.fi&0xfffff {
				fail(sp+".wire.flowlabel", "FlowInfo %#x: outer flowlabel 0x%05x, want 0x%05x (%s)", s.fi, fl, s.fi&0xfffff, w)
			} else {
				pass(sp+".wire.flowlabel", "%s", w)
			}
		}
		// encapsulation limit option: present unless IGN_ENCAP_LIMIT
		switch {
		case s.fl&tnlIgnEncap != 0 && w.destop:
			fail(sp+".wire.encaplimit", "TnlFlags has IGN_ENCAP_LIMIT but the kernel still adds the encapsulation limit option")
		case s.fl&tnlIgnEncap == 0 && !w.destop:
			fail(sp+".wire.encaplimit", "encapsulation limit option missing although IGN_ENCAP_LIMIT is not set")
		case w.destop:
			pass(sp+".wire.encaplimit", "option present, limit %d", w.encLimit)
		default:
			pass(sp+".wire.encaplimit", "no option")
		}
	}
}

// Read, modify, write: LinkByName (TnlFlags then carries the kernel's
// capability bits), change FlowInfo, LinkModify.
func checkRMW(o v6Ops) {
	p := o.kind + ".rmw"
	name := "r" + o.kind
	const fi0, fi1 = 0x02012345, 0x00f54321
	l := o.mk(name, net.ParseIP("2001:db8:1::1"), net.ParseIP(o.remote), fi0, tnlOrigTclass)
	defer del(name) // registered first: LinkAdd may panic after the link exists
	if err := netlink.LinkAdd(l); err != nil {
		fail(p+".add", "%v", err)
		return
	}
	_, d0, err := kernelGRE(name)
	if err != nil {
		envf(p, "RTM_GETLINK: %v", err)
		return
	}
	convOK := len(d0[greFlowinfo]) == 4 && binary.BigEndian.Uint32(d0[greFlowinfo])&flowinfoMask == fi0&flowinfoMask
	rl, err := netlink.LinkByName(name)
	if err != nil {
		fail(p+".get", "%v", err)
		return
	}
	_, fl, ok := o.get(rl)
	if !ok {
		fail(p+".get", "LinkByName returned %T", rl)
		return
	}
	rmwReset(rl, o.tap)
	o.set(rl, fi1, fl) // keep the TnlFlags LinkByName returned
	if err := netlink.LinkModify(rl); err != nil {
		fail(p+".modify", "LinkModify of a LinkByName object (TnlFlags %#x as read): %v", fl, err)
		return
	}
	pass(p+".modify", "accepted (TnlFlags %#x as read)", fl)
	_, d, err := kernelGRE(name)
	if err != nil {
		envf(p, "RTM_GETLINK: %v", err)
		return
	}
	if len(d[greFlags]) != 4 || binary.NativeEndian.Uint32(d[greFlags])&uapiFlagMask != tnlOrigTclass {
		fail(p+".kernel-tnlflags", "kernel flags %s, want uapi bits %#x", hexb(d[greFlags]), tnlOrigTclass)
	} else {
		pass(p+".kernel-tnlflags", "kernel flags %s", hexb(d[greFlags]))
	}
	if convOK {
		if len(d[greFlowinfo]) != 4 || binary.BigEndian.Uint32(d[greFlowinfo])&flowinfoMask != fi1 {
			fail(p+".kernel-flowinfo", "kernel FLOWINFO %s, want %#x", hexb(d[greFlowinfo]), fi1)
		} else {
			pass(p+".kernel-flowinfo", "kernel FLOWINFO %s", hexb(d[greFlowinfo]))
		}
	}
}

// ---- packet capture on the underlay ----

type capture struct {
	fd    int
	under netlink.Link
}

func newCapture() (*capture, error) {
	if err := netlink.LinkAdd(&netlink.Dummy{LinkAttrs: attrs("under0")}); err != nil {
		return nil, err
	}
	u, err := netlink.LinkByName("under0")
	if err != nil {
		return nil, err
	}
	if err := netlink.LinkSetUp(u); err != nil {
		return nil, err
	}
	a, _ := netlink.ParseAddr("2001:db8:1::1/64")
	a.Flags = unix.IFA_F_NODAD
	if err := netlink.AddrAdd(u, a); err != nil {
		return nil, err
	}
	fd, err := unix.Socket(unix.AF_PACKET, unix.SOCK_RAW, int(htons(unix.ETH_P_ALL)))
	if err != nil {
		return nil, err
	}
	if err := unix.Bind(fd, &unix.SockaddrLinklayer{Protocol: htons(unix.ETH_P_ALL), Ifindex: u.Attrs().Index}); err != nil {
		return nil, err
	}
	tv := unix.Timeval{Usec: 200000}
	unix.SetsockoptTimeval(fd, unix.SOL_SOCKET, unix.SO_RCVTIMEO, &tv)
	return &capture{fd: fd, under: u}, nil
}

func htons(v uint16) uint16 { return v<<8 | v>>8 }

var nonce = time.Now().UnixNano()

// send pushes one UDP packet with a unique payload through the tunnel and
// returns the outer GRE packet on the underlay that carries that payload.
func (c *capture) send(l netlink.Link, tap bool, remote string, dst, step int) wireResult {
	if c == nil {
		return wireResult{}
	}
	rip := net.ParseIP(remote).To16()
	inner := net.IPv4(10, byte(20+dst), byte(step+1), 2)
	if tap {
		// A static neighbour so the tap carries the IPv4 packet itself, not
		// ARP: before v6.0 (41337f52b967) non-IP payloads always got tclass 0.
		err := netlink.NeighAdd(&netlink.Neigh{LinkIndex: l.Attrs().Index, State: netlink.NUD_PERMANENT,
			IP: inner, HardwareAddr: net.HardwareAddr{2, 0, 0, 0, 0, 2}})
		if err != nil {
			envf(fmt.Sprintf("capture.neigh.%d.%d", dst, step), "NeighAdd: %v", err)
			return wireResult{}
		}
	}
	token := []byte(fmt.Sprintf("grade-%d-%d-%d", dst, step, nonce))
	time.Sleep(100 * time.Millisecond)
	conn, err := net.Dial("udp4", fmt.Sprintf("%s:9", inner))
	if err != nil {
		return wireResult{}
	}
	if raw, err := conn.(*net.UDPConn).SyscallConn(); err == nil {
		raw.Control(func(f uintptr) { syscall.SetsockoptInt(int(f), syscall.IPPROTO_IP, syscall.IP_TOS, innerTOS) })
	}
	conn.Write(token)
	conn.Close()
	buf := make([]byte, 4096)
	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		n, _, err := unix.Recvfrom(c.fd, buf, 0)
		if err != nil {
			continue
		}
		b := buf[:n]
		if n < 14+40 || b[12] != 0x86 || b[13] != 0xdd || !bytes.Contains(b, token) {
			continue
		}
		ip6 := b[14:]
		if !net.IP(ip6[24:40]).Equal(rip) {
			continue
		}
		nh, off, dest, lim := ip6[6], 40, false, -1
		if nh == 60 && len(ip6) > off+2 {
			ext := ip6[off : off+int(ip6[off+1]+1)*8]
			for i := 2; i+1 < len(ext); { // TLVs; type 4 = tunnel encap limit
				if ext[i] == 0 {
					i++
					continue
				}
				if ext[i] == 4 && i+2 < len(ext) {
					lim = int(ext[i+2])
				}
				i += 2 + int(ext[i+1])
			}
			nh, off, dest = ip6[off], off+len(ext), true
		}
		if nh != 47 {
			continue
		}
		return wireResult{ok: true, word: binary.BigEndian.Uint32(ip6[0:4]), destop: dest, encLimit: lim}
	}
	return wireResult{}
}

func printReviews() {
	if len(reviews) == 0 {
		return
	}
	type key struct {
		set uint32
		raw string
	}
	groups := map[key][]reviewEntry{}
	order := []key{}
	for _, r := range reviews {
		k := key{r.set, hexb(r.raw)}
		if _, ok := groups[k]; !ok {
			order = append(order, k)
		}
		groups[k] = append(groups[k], r)
	}
	sort.SliceStable(order, func(i, j int) bool { return order[i].set < order[j].set })
	fmt.Println("REVIEW-BEGIN")
	fmt.Println("FlowInfo: the library round-trips it, but the kernel applies a different traffic class/flow label than the PR convention (IPv6 header word in host order) predicts.")
	for _, k := range order {
		g := groups[k]
		where := []string{}
		wire := ""
		for _, r := range g {
			where = append(where, fmt.Sprintf("%s (TnlFlags %#x)", r.where, r.tnlFl))
			if wire == "" && r.wire.ok && r.tnlFl&(tnlOrigTclass|tnlOrigFlow) == 0 {
				wire = "; on the wire " + tcFl(r.wire.word)
			}
		}
		fmt.Printf("  set 0x%08x -> kernel attr %s, applies %s%s; PR convention: %s  [%s]\n",
			k.set, k.raw, tcFl(g[0].applied), wire, tcFl(k.set), strings.Join(where, ", "))
	}
	fmt.Println("REVIEW-END")
}

func main() {
	if lo, err := netlink.LinkByName("lo"); err == nil {
		netlink.LinkSetUp(lo)
	}
	guard("gre.ignoredf", func() { checkIgnoreDf(gretunDf) })
	guard("gretap.ignoredf", func() { checkIgnoreDf(gretapDf) })
	guard("gre.rmw", func() { checkRMWDf(gretunDf) })
	guard("gretap.rmw", func() { checkRMWDf(gretapDf) })

	var parent uint32
	guard("existing.setup", func() {
		if err := netlink.LinkAdd(&netlink.Dummy{LinkAttrs: attrs("reg0")}); err != nil {
			envf("existing.setup", "%v", err)
			return
		}
		if r, err := net.InterfaceByName("reg0"); err == nil {
			parent = uint32(r.Index)
		}
	})
	if parent != 0 {
		v4l, v4r := net.IPv4(10, 0, 5, 1), net.IPv4(10, 0, 5, 2)
		v6l, v6r := net.ParseIP("2001:db8:5::1"), net.ParseIP("2001:db8:5::2")
		for _, o := range []regOps{regGretun(false, v4l, v4r), regGretap(false, v4l, net.IPv4(10, 0, 5, 3)),
			regGretun(true, v6l, v6r), regGretap(true, v6l, net.ParseIP("2001:db8:5::3"))} {
			o := o
			guard(o.kind+".existing", func() { checkRegression(o, parent) })
		}
	}

	var c *capture
	guard("setup.underlay", func() {
		var err error
		if c, err = newCapture(); err != nil {
			envf("setup.underlay", "%v", err)
			c = nil
		}
	})
	guard("ip6gre", func() { checkV6(ip6gre, c, 0) })
	guard("ip6gretap", func() { checkV6(ip6gretap, c, 1) })
	guard("ip6gre.rmw", func() { checkRMW(ip6gre) })
	guard("ip6gretap.rmw", func() { checkRMW(ip6gretap) })

	printReviews()
	fmt.Printf("GRADER DONE fail=%d review=%d env=%d\n", nFail, nReview, nEnv)
	os.Stdout.Sync()
}
