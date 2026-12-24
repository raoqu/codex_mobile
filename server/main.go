// A private TCP forwarder. The mobile device still verifies the Mac's TLS pin.
package main

import (
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"time"
)

var revision = "dev"

func private(address string) bool {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return false
	}
	ip := net.ParseIP(host)
	return ip.IsPrivate() || ip.IsLoopback()
}
func forward(client net.Conn, target string) {
	defer client.Close()
	if !private(client.RemoteAddr().String()) {
		return
	}
	pipe(client, target)
}
func pipe(client net.Conn, target string) {
	upstream, err := net.DialTimeout("tcp", target, 5*time.Second)
	if err != nil {
		return
	}
	defer upstream.Close()
	end := time.Now().Add(6 * time.Hour)
	client.SetDeadline(end)
	upstream.SetDeadline(end)
	done := make(chan struct{}, 2)
	copyStream := func(to, from net.Conn) { io.Copy(to, from); done <- struct{}{} }
	go copyStream(client, upstream)
	go copyStream(upstream, client)
	<-done
}
func main() {
	listen := flag.String("listen", "127.0.0.1:8766", "private IP:port")
	target := flag.String("target", "127.0.0.1:8765", "private host IP:port")
	version := flag.Bool("version", false, "show revision")
	routes := flag.String("routes", "", "enable WebSocket relay behind a loopback HTTPS proxy")
	flag.Parse()
	if *version {
		fmt.Println(revision)
		return
	}
	if *routes != "" {
		log.Fatal(serveTunnel(*listen, *routes))
	}
	if !private(*listen) || !private(*target) || *listen == *target {
		log.Fatal("use distinct private IP:port addresses")
	}
	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatal(err)
	}
	log.Printf("codex-mobile relay %s listening on %s", revision, ln.Addr())
	slots := make(chan struct{}, 64)
	for {
		c, err := ln.Accept()
		if err != nil {
			log.Fatal(err)
		}
		select {
		case slots <- struct{}{}:
			go func() { defer func() { <-slots }(); forward(c, *target) }()
		default:
			c.Close()
		}
	}
}
