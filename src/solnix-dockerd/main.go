// solnix-dockerd: a Docker Engine API subset over illumos zones (solnix brand, shared store).
// See DOCKER-PLAN.md (P1). MIT licence. Go stdlib only.
package main

import (
	"bufio"
	"encoding/binary"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const apiVersion = "1.44"

var (
	version   = "0.1.0"
	stateDir  = flag.String("state", "/var/lib/solnix/docker", "container state and zone roots")
	imagesDir = flag.String("images", "/etc/solnix-docker/images", "image store: one <name>.json per image")
	sockPath  = flag.String("socket", "/var/run/docker.sock", "unix socket to listen on")
	installEnv = flag.String("install-env", "", "the solnix brand's install settings file (ZONE_MODE=shared)")
	zoneBin   = flag.String("zone-bin", "/usr/sbin", "where zonecfg/zoneadm/zlogin live")
)

// Image: a store path plus a default config (DOCKER-PLAN.md "Native illumos images").
type Image struct {
	Name       string   `json:"name"`
	Path       string   `json:"path"`
	Cmd        []string `json:"cmd"`
	Env        []string `json:"env"`
	WorkingDir string   `json:"workingDir"`
}

func (im *Image) id() string { return "sha256:" + fmt.Sprintf("%064x", fnv64(im.Name+"\x00"+im.Path)) }

func fnv64(s string) uint64 {
	h := uint64(14695981039346656037)
	for i := 0; i < len(s); i++ {
		h ^= uint64(s[i])
		h *= 1099511628211
	}
	return h
}

type Container struct {
	ID       string    `json:"id"`
	Name     string    `json:"name"`
	Zone     string    `json:"zone"`
	Image    string    `json:"image"`
	Cmd      []string  `json:"cmd"`
	Env      []string  `json:"env"`
	WorkDir  string    `json:"workDir"`
	Created  time.Time `json:"created"`
	Status   string    `json:"status"` // created running exited
	ExitCode int       `json:"exitCode"`
	Started  time.Time `json:"started"`
	Finished time.Time `json:"finished"`
	AutoRm   bool      `json:"autoRemove"`
	Killed   bool      `json:"killed"`

	mu      sync.Mutex
	done    chan struct{}
	proc    *exec.Cmd
	removed chan struct{}
	subs    []chan frame
}

type frame struct {
	stream byte
	data   []byte
}

type Exec struct {
	ID       string
	CID      string
	Cmd      []string
	Running  bool
	ExitCode int
	Attach   bool
}

type Daemon struct {
	mu    sync.Mutex
	conts map[string]*Container
	execs map[string]*Exec
}

var d = &Daemon{conts: map[string]*Container{}, execs: map[string]*Exec{}}

func randID() string {
	b := make([]byte, 32)
	f, err := os.Open("/dev/urandom")
	if err != nil {
		log.Fatal(err)
	}
	defer f.Close()
	if _, err := io.ReadFull(f, b); err != nil {
		log.Fatal(err)
	}
	return fmt.Sprintf("%x", b)
}

// ---------- errors: Docker's shape, {"message": ...} ----------

func derr(w http.ResponseWriter, code int, format string, a ...any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(map[string]string{"message": fmt.Sprintf(format, a...)})
}

func jsonOut(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(v)
}

// ---------- images ----------

func loadImages() (map[string]*Image, error) {
	ims := map[string]*Image{}
	ents, err := os.ReadDir(*imagesDir)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return ims, nil
		}
		return nil, err
	}
	for _, e := range ents {
		if !strings.HasSuffix(e.Name(), ".json") {
			continue
		}
		b, err := os.ReadFile(filepath.Join(*imagesDir, e.Name()))
		if err != nil {
			return nil, err
		}
		var im Image
		if err := json.Unmarshal(b, &im); err != nil {
			return nil, fmt.Errorf("%s: %v", e.Name(), err)
		}
		if im.Name == "" {
			im.Name = strings.TrimSuffix(e.Name(), ".json")
		}
		if !strings.HasPrefix(im.Path, "/nix/store/") {
			return nil, fmt.Errorf("%s: path %q is not a store path", e.Name(), im.Path)
		}
		ims[im.Name] = &im
	}
	return ims, nil
}

func findImage(ref string) (*Image, error) {
	ims, err := loadImages()
	if err != nil {
		return nil, err
	}
	r := strings.TrimSuffix(ref, ":latest")
	if im := ims[r]; im != nil {
		return im, nil
	}
	for _, im := range ims {
		if im.id() == ref || strings.TrimPrefix(im.id(), "sha256:") == ref {
			return im, nil
		}
	}
	return nil, nil
}

// ---------- zones ----------

func zcmd(name string, args ...string) *exec.Cmd {
	return exec.Command(filepath.Join(*zoneBin, name), args...)
}

func zrun(name string, args ...string) error {
	out, err := zcmd(name, args...).CombinedOutput()
	if err != nil {
		return fmt.Errorf("%s %s: %v: %s", name, strings.Join(args, " "), err, strings.TrimSpace(string(out)))
	}
	return nil
}

func zoneState(z string) string {
	out, err := zcmd("zoneadm", "-z", z, "list", "-p").Output()
	if err != nil {
		return ""
	}
	f := strings.Split(strings.TrimSpace(string(out)), ":")
	if len(f) < 3 {
		return ""
	}
	return f[2]
}

func zonecfgText(c *Container) string {
	return strings.Join([]string{
		"create -F -b",
		"set brand=solnix",
		"set zonepath=" + filepath.Join(*stateDir, "zones", c.Zone),
		"set autoboot=false",
		"set ip-type=exclusive", // no net resource: a container with no network (P1)
		"set limitpriv=default",
		"add fs", "set dir=/nix/store", "set special=/nix/store", "set type=lofs", "add options [ro,nodevices]", "end",
		"add attr", "set name=solnix-zone", "set type=string", "set value=docker", "end",
		"add attr", "set name=solnix-install", "set type=string", "set value=" + *installEnv, "end",
		"commit", "",
	}, "\n")
}

func (c *Container) dir() string { return filepath.Join(*stateDir, "containers", c.ID) }

func (c *Container) save() error {
	b, err := json.Marshal(c)
	if err != nil {
		return err
	}
	tmp := filepath.Join(c.dir(), "state.json.tmp")
	if err := os.WriteFile(tmp, b, 0600); err != nil {
		return err
	}
	return os.Rename(tmp, filepath.Join(c.dir(), "state.json"))
}

func createZone(c *Container) error {
	if err := os.MkdirAll(filepath.Join(*stateDir, "zones"), 0700); err != nil {
		return err
	}
	zp := filepath.Join(*stateDir, "zones", c.Zone)
	if err := os.Mkdir(zp, 0700); err != nil {
		return err
	}
	cfg := filepath.Join(c.dir(), "zonecfg")
	if err := os.WriteFile(cfg, []byte(zonecfgText(c)), 0600); err != nil {
		return err
	}
	if err := zrun("zonecfg", "-z", c.Zone, "-f", cfg); err != nil {
		return err
	}
	if err := zrun("zoneadm", "-z", c.Zone, "install"); err != nil {
		zrun("zonecfg", "-z", c.Zone, "delete", "-F")
		return err
	}
	return nil
}

func destroyZone(z string) error {
	switch zoneState(z) {
	case "":
		return nil
	case "running", "ready", "shutting_down", "down":
		if err := zrun("zoneadm", "-z", z, "halt"); err != nil {
			return err
		}
	}
	if s := zoneState(z); s == "installed" || s == "incomplete" {
		if err := zrun("zoneadm", "-z", z, "uninstall", "-F"); err != nil {
			return err
		}
	}
	if err := zrun("zonecfg", "-z", z, "delete", "-F"); err != nil {
		return err
	}
	return os.RemoveAll(filepath.Join(*stateDir, "zones", z))
}

// shq: one argv word for zlogin's remote shell
func shq(s string) string { return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'" }

// zloginArgs: the container's environment and working dir, then its argv, as one shell command in the zone
func zloginArgs(c *Container, argv []string, env []string) []string {
	var b strings.Builder
	if c.WorkDir != "" {
		b.WriteString("cd " + shq(c.WorkDir) + " && ")
	}
	b.WriteString("exec /usr/bin/env")
	for _, e := range env {
		b.WriteString(" " + shq(e))
	}
	for _, a := range argv {
		b.WriteString(" " + shq(a))
	}
	return []string{"-S", c.Zone, b.String()}
}

func (c *Container) env(extra []string) []string {
	im, _ := findImage(c.Image)
	path := "/usr/bin:/usr/sbin:/sbin"
	if im != nil {
		path = im.Path + "/bin:" + path
	}
	env := []string{"PATH=" + path, "HOME=/root", "HOSTNAME=" + c.ID[:12]}
	env = append(env, c.Env...)
	return append(env, extra...)
}

// ---------- logs: a JSON-lines file per container, fanned out to attached clients ----------

type logLine struct {
	Stream string    `json:"stream"`
	Time   time.Time `json:"time"`
	Data   []byte    `json:"data"`
}

func (c *Container) pump(r io.Reader, stream byte, lf *os.File, lmu *sync.Mutex, wg *sync.WaitGroup) {
	defer wg.Done()
	buf := make([]byte, 32*1024)
	for {
		n, err := r.Read(buf)
		if n > 0 {
			data := append([]byte(nil), buf[:n]...)
			name := "stdout"
			if stream == 2 {
				name = "stderr"
			}
			b, _ := json.Marshal(logLine{Stream: name, Time: time.Now().UTC(), Data: data})
			lmu.Lock()
			lf.Write(append(b, '\n'))
			lmu.Unlock()
			c.mu.Lock()
			for _, s := range c.subs {
				select {
				case s <- frame{stream, data}:
				default: // a slow client loses output; the log file keeps it
				}
			}
			c.mu.Unlock()
		}
		if err != nil {
			return
		}
	}
}

func start(c *Container) error {
	c.mu.Lock()
	if c.Status == "running" {
		c.mu.Unlock()
		return nil
	}
	c.mu.Unlock()
	if err := zrun("zoneadm", "-z", c.Zone, "boot"); err != nil {
		return err
	}
	// zlogin needs the zone's init up; the solnix zone's init is a shell script, so wait for zlogin to answer
	ok := false
	for i := 0; i < 60; i++ {
		if zcmd("zlogin", "-S", c.Zone, "/usr/bin/true").Run() == nil {
			ok = true
			break
		}
		time.Sleep(500 * time.Millisecond)
	}
	if !ok {
		return fmt.Errorf("zone %s booted but zlogin never answered", c.Zone)
	}
	cmd := zcmd("zlogin", zloginArgs(c, c.Cmd, c.env(nil))...)
	cmd.Stdin = nil
	so, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	se, err := cmd.StderrPipe()
	if err != nil {
		return err
	}
	lf, err := os.OpenFile(filepath.Join(c.dir(), "log.jsonl"), os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		lf.Close()
		return err
	}
	c.mu.Lock()
	c.proc, c.Status, c.Started, c.done = cmd, "running", time.Now().UTC(), make(chan struct{})
	c.save()
	c.mu.Unlock()
	var wg sync.WaitGroup
	var lmu sync.Mutex
	wg.Add(2)
	go c.pump(so, 1, lf, &lmu, &wg)
	go c.pump(se, 2, lf, &lmu, &wg)
	go func() {
		wg.Wait()
		err := cmd.Wait()
		lf.Close()
		code := 0
		if err != nil {
			var ee *exec.ExitError
			if errors.As(err, &ee) {
				code = ee.ExitCode()
			} else {
				code = 125
			}
		}
		c.mu.Lock()
		if c.Killed {
			c.ExitCode = 137 // as Docker after SIGKILL; P3 adds the SIGTERM grace
		} else {
			c.ExitCode = code
		}
		c.Status, c.Finished, c.proc = "exited", time.Now().UTC(), nil
		for _, s := range c.subs {
			close(s)
		}
		c.subs = nil
		c.save()
		done, autorm := c.done, c.AutoRm
		c.mu.Unlock()
		if s := zoneState(c.Zone); s == "running" || s == "ready" {
			if err := zrun("zoneadm", "-z", c.Zone, "halt"); err != nil {
				log.Printf("halt %s: %v", c.Zone, err)
			}
		}
		close(done)
		if autorm {
			if err := remove(c); err != nil {
				log.Printf("auto-remove %s: %v", c.ID[:12], err)
			}
		}
	}()
	return nil
}

func stop(c *Container) error {
	c.mu.Lock()
	running, done := c.Status == "running", c.done
	if running {
		c.Killed = true
	}
	c.mu.Unlock()
	if !running {
		return nil
	}
	if err := zrun("zoneadm", "-z", c.Zone, "halt"); err != nil {
		return err
	}
	select {
	case <-done:
	case <-time.After(60 * time.Second):
		return fmt.Errorf("container %s did not exit after halt", c.ID[:12])
	}
	return nil
}

func remove(c *Container) error {
	if err := destroyZone(c.Zone); err != nil {
		return err
	}
	if err := os.RemoveAll(c.dir()); err != nil {
		return err
	}
	d.mu.Lock()
	delete(d.conts, c.ID)
	d.mu.Unlock()
	c.mu.Lock()
	if c.removed != nil {
		close(c.removed)
		c.removed = nil
	}
	c.mu.Unlock()
	return nil
}

func lookup(ref string) *Container {
	d.mu.Lock()
	defer d.mu.Unlock()
	ref = strings.TrimPrefix(ref, "/")
	if c := d.conts[ref]; c != nil {
		return c
	}
	var hit *Container
	for _, c := range d.conts {
		if c.Name == ref {
			return c
		}
		if len(ref) >= 3 && strings.HasPrefix(c.ID, ref) {
			if hit != nil {
				return nil
			}
			hit = c
		}
	}
	return hit
}

var nameRe = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_.-]*$`)

// ---------- HTTP: the stream framing (stdcopy) ----------

func writeFrame(w io.Writer, stream byte, p []byte) error {
	var h [8]byte
	h[0] = stream
	binary.BigEndian.PutUint32(h[4:], uint32(len(p)))
	if _, err := w.Write(h[:]); err != nil {
		return err
	}
	_, err := w.Write(p)
	return err
}

func hijack(w http.ResponseWriter, r *http.Request) (net.Conn, *bufio.ReadWriter, error) {
	hj, ok := w.(http.Hijacker)
	if !ok {
		return nil, nil, errors.New("no hijack")
	}
	conn, rw, err := hj.Hijack()
	if err != nil {
		return nil, nil, err
	}
	if r.Header.Get("Upgrade") != "" {
		fmt.Fprintf(rw, "HTTP/1.1 101 UPGRADED\r\nContent-Type: application/vnd.docker.multiplexed-stream\r\nConnection: Upgrade\r\nUpgrade: tcp\r\n\r\n")
	} else {
		fmt.Fprintf(rw, "HTTP/1.1 200 OK\r\nContent-Type: application/vnd.docker.multiplexed-stream\r\n\r\n")
	}
	rw.Flush()
	return conn, rw, nil
}

// ---------- handlers ----------

type route struct {
	method string
	re     *regexp.Regexp
	h      func(http.ResponseWriter, *http.Request, []string)
}

var routes []route

func handle(method, pattern string, h func(http.ResponseWriter, *http.Request, []string)) {
	routes = append(routes, route{method, regexp.MustCompile("^" + pattern + "$"), h})
}

var verRe = regexp.MustCompile(`^/v[0-9]+\.[0-9]+(/.*)$`)

func serve(w http.ResponseWriter, r *http.Request) {
	p := r.URL.Path
	if m := verRe.FindStringSubmatch(p); m != nil {
		p = m[1]
	}
	w.Header().Set("Api-Version", apiVersion)
	w.Header().Set("Ostype", "illumos")
	w.Header().Set("Server", "solnix-dockerd/"+version)
	pathHit := false
	for _, rt := range routes {
		m := rt.re.FindStringSubmatch(p)
		if m == nil {
			continue
		}
		pathHit = true
		if rt.method == r.Method || (rt.method == "GET" && r.Method == "HEAD") {
			rt.h(w, r, m[1:])
			return
		}
	}
	if pathHit {
		derr(w, http.StatusMethodNotAllowed, "%s %s: method not allowed", r.Method, p)
		return
	}
	derr(w, http.StatusNotImplemented, "solnix-dockerd: %s %s is not implemented (DOCKER-PLAN.md lists the supported subset)", r.Method, p)
}

func init() {
	handle("GET", "/_ping", func(w http.ResponseWriter, r *http.Request, _ []string) {
		w.Header().Set("Content-Type", "text/plain; charset=utf-8")
		w.Header().Set("Cache-Control", "no-cache, no-store, must-revalidate")
		w.Header().Set("Builder-Version", "1")
		if r.Method != "HEAD" {
			io.WriteString(w, "OK")
		}
	})
	handle("GET", "/version", func(w http.ResponseWriter, r *http.Request, _ []string) {
		jsonOut(w, 200, map[string]any{
			"Platform":      map[string]string{"Name": "solnix-dockerd"},
			"Version":       version,
			"ApiVersion":    apiVersion,
			"MinAPIVersion": "1.40",
			"Os":            "illumos",
			"Arch":          runtime.GOARCH,
			"GoVersion":     runtime.Version(),
			"KernelVersion": uname(),
			"Components": []map[string]any{{"Name": "Engine", "Version": version,
				"Details": map[string]string{"ApiVersion": apiVersion, "MinAPIVersion": "1.40", "Os": "illumos", "Arch": runtime.GOARCH}}},
		})
	})
	handle("GET", "/info", func(w http.ResponseWriter, r *http.Request, _ []string) {
		ims, _ := loadImages()
		d.mu.Lock()
		n, run := len(d.conts), 0
		for _, c := range d.conts {
			if c.Status == "running" {
				run++
			}
		}
		d.mu.Unlock()
		host, _ := os.Hostname()
		jsonOut(w, 200, map[string]any{
			"ID": "solnix", "Containers": n, "ContainersRunning": run, "ContainersPaused": 0, "ContainersStopped": n - run,
			"Images": len(ims), "Driver": "zones", "OperatingSystem": "solnix", "OSType": "illumos", "Architecture": runtime.GOARCH,
			"KernelVersion": uname(), "NCPU": runtime.NumCPU(), "Name": host, "ServerVersion": version,
			"DockerRootDir": *stateDir, "Runtimes": map[string]any{"zones": map[string]string{"path": "zoneadm"}},
			"DefaultRuntime": "zones", "SecurityOptions": []string{}, "Plugins": map[string]any{"Volume": []string{}, "Network": []string{"none"}},
		})
	})
	handle("GET", "/images/json", func(w http.ResponseWriter, r *http.Request, _ []string) {
		ims, err := loadImages()
		if err != nil {
			derr(w, 500, "image store: %v", err)
			return
		}
		out := []map[string]any{}
		names := make([]string, 0, len(ims))
		for n := range ims {
			names = append(names, n)
		}
		sort.Strings(names)
		for _, n := range names {
			im := ims[n]
			out = append(out, map[string]any{"Id": im.id(), "RepoTags": []string{n + ":latest"}, "RepoDigests": []string{},
				"Created": 0, "Size": 0, "SharedSize": -1, "Labels": map[string]string{"solnix.store-path": im.Path}, "Containers": -1, "ParentId": ""})
		}
		jsonOut(w, 200, out)
	})
	handle("GET", "/images/([^/]+(?:/[^/]+)*)/json", func(w http.ResponseWriter, r *http.Request, m []string) {
		im, err := findImage(m[0])
		if err != nil {
			derr(w, 500, "image store: %v", err)
			return
		}
		if im == nil {
			derr(w, 404, "No such image: %s", m[0])
			return
		}
		jsonOut(w, 200, map[string]any{"Id": im.id(), "RepoTags": []string{im.Name + ":latest"}, "Os": "illumos", "Architecture": runtime.GOARCH,
			"Config": map[string]any{"Cmd": im.Cmd, "Env": im.Env, "WorkingDir": im.WorkingDir}, "Size": 0})
	})
	handle("POST", "/images/create", func(w http.ResponseWriter, r *http.Request, _ []string) {
		derr(w, 501, "solnix-dockerd: pull is not implemented: images are Nix store paths declared in %s (DOCKER-PLAN.md P4/P5)", *imagesDir)
	})
	handle("POST", "/containers/create", createH)
	handle("GET", "/containers/json", psH)
	handle("GET", "/containers/([^/]+)/json", inspectH)
	handle("POST", "/containers/([^/]+)/start", func(w http.ResponseWriter, r *http.Request, m []string) {
		c := lookup(m[0])
		if c == nil {
			derr(w, 404, "No such container: %s", m[0])
			return
		}
		c.mu.Lock()
		st := c.Status
		c.mu.Unlock()
		if st == "running" {
			w.WriteHeader(304)
			return
		}
		if st == "exited" {
			derr(w, 501, "solnix-dockerd: restarting an exited container is not implemented")
			return
		}
		if err := start(c); err != nil {
			derr(w, 500, "start %s: %v", c.ID[:12], err)
			return
		}
		w.WriteHeader(204)
	})
	handle("POST", "/containers/([^/]+)/(?:stop|kill)", func(w http.ResponseWriter, r *http.Request, m []string) {
		c := lookup(m[0])
		if c == nil {
			derr(w, 404, "No such container: %s", m[0])
			return
		}
		c.mu.Lock()
		st := c.Status
		c.mu.Unlock()
		if st != "running" {
			if strings.HasSuffix(r.URL.Path, "/kill") {
				derr(w, 409, "Container %s is not running", c.ID[:12])
			} else {
				w.WriteHeader(304)
			}
			return
		}
		if err := stop(c); err != nil {
			derr(w, 500, "stop %s: %v", c.ID[:12], err)
			return
		}
		w.WriteHeader(204)
	})
	handle("DELETE", "/containers/([^/]+)", func(w http.ResponseWriter, r *http.Request, m []string) {
		c := lookup(m[0])
		if c == nil {
			derr(w, 404, "No such container: %s", m[0])
			return
		}
		c.mu.Lock()
		st := c.Status
		c.mu.Unlock()
		if st == "running" {
			if r.URL.Query().Get("force") != "1" && r.URL.Query().Get("force") != "true" {
				derr(w, 409, "cannot remove container %s: container is running: stop the container before removing or force remove", c.ID[:12])
				return
			}
			if err := stop(c); err != nil {
				derr(w, 500, "stop %s: %v", c.ID[:12], err)
				return
			}
		}
		if err := remove(c); err != nil {
			derr(w, 500, "remove %s: %v", c.ID[:12], err)
			return
		}
		w.WriteHeader(204)
	})
	handle("POST", "/containers/([^/]+)/wait", waitH)
	handle("POST", "/containers/([^/]+)/attach", attachH)
	handle("GET", "/containers/([^/]+)/logs", logsH)
	handle("POST", "/containers/([^/]+)/exec", execCreateH)
	handle("POST", "/exec/([^/]+)/start", execStartH)
	handle("GET", "/exec/([^/]+)/json", execInspectH)
	handle("POST", "/containers/([^/]+)/resize", func(w http.ResponseWriter, r *http.Request, m []string) { w.WriteHeader(200) })
	handle("POST", "/exec/([^/]+)/resize", func(w http.ResponseWriter, r *http.Request, m []string) { w.WriteHeader(200) })
}

func uname() string {
	out, err := exec.Command("/usr/bin/uname", "-v").Output()
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(out))
}

type createReq struct {
	Image        string
	Cmd          []string
	Entrypoint   []string
	Env          []string
	WorkingDir   string
	Tty          bool
	OpenStdin    bool
	NetworkDisabled bool
	HostConfig   struct {
		AutoRemove  bool
		NetworkMode string
		Binds       []string
		PortBindings map[string]any
		Privileged  bool
	}
}

func createH(w http.ResponseWriter, r *http.Request, _ []string) {
	var req createReq
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req); err != nil {
		derr(w, 400, "invalid JSON: %v", err)
		return
	}
	if req.Tty {
		derr(w, 501, "solnix-dockerd: -t (a TTY) is not implemented yet")
		return
	}
	if req.OpenStdin {
		derr(w, 501, "solnix-dockerd: -i (stdin) is not implemented yet")
		return
	}
	if len(req.HostConfig.Binds) > 0 || len(req.HostConfig.PortBindings) > 0 || req.HostConfig.Privileged {
		derr(w, 501, "solnix-dockerd: volumes, published ports and --privileged are not implemented yet (DOCKER-PLAN.md P2/P3)")
		return
	}
	if p := r.URL.Query().Get("platform"); p != "" && !strings.HasPrefix(p, "illumos") {
		derr(w, 501, "solnix-dockerd: platform %s needs the lx brand (DOCKER-PLAN.md P5)", p)
		return
	}
	im, err := findImage(req.Image)
	if err != nil {
		derr(w, 500, "image store: %v", err)
		return
	}
	if im == nil {
		derr(w, 404, "No such image: %s", req.Image)
		return
	}
	name := strings.TrimPrefix(r.URL.Query().Get("name"), "/")
	if name != "" && !nameRe.MatchString(name) {
		derr(w, 400, "Invalid container name (%s), only [a-zA-Z0-9][a-zA-Z0-9_.-] are allowed", name)
		return
	}
	argv := append(append([]string{}, req.Entrypoint...), req.Cmd...)
	if len(argv) == 0 {
		argv = im.Cmd
	}
	if len(argv) == 0 {
		derr(w, 400, "no command specified")
		return
	}
	id := randID()
	if name == "" {
		name = "c" + id[:12]
	}
	d.mu.Lock()
	for _, o := range d.conts {
		if o.Name == name {
			d.mu.Unlock()
			derr(w, 409, "Conflict. The container name \"/%s\" is already in use by container \"%s\"", name, o.ID)
			return
		}
	}
	wd := req.WorkingDir
	if wd == "" {
		wd = im.WorkingDir
	}
	c := &Container{ID: id, Name: name, Zone: "dk" + id[:12], Image: im.Name, Cmd: argv, Env: append(append([]string{}, im.Env...), req.Env...),
		WorkDir: wd, Created: time.Now().UTC(), Status: "creating", AutoRm: req.HostConfig.AutoRemove, removed: make(chan struct{})}
	d.conts[id] = c
	d.mu.Unlock()
	fail := func(code int, format string, a ...any) {
		d.mu.Lock()
		delete(d.conts, id)
		d.mu.Unlock()
		os.RemoveAll(c.dir())
		derr(w, code, format, a...)
	}
	if err := os.MkdirAll(c.dir(), 0700); err != nil {
		fail(500, "%v", err)
		return
	}
	if err := createZone(c); err != nil {
		fail(500, "create zone: %v", err)
		return
	}
	c.mu.Lock()
	c.Status = "created"
	c.save()
	c.mu.Unlock()
	jsonOut(w, 201, map[string]any{"Id": id, "Warnings": []string{}})
}

func statusText(c *Container) string {
	switch c.Status {
	case "running":
		return "Up " + time.Since(c.Started).Round(time.Second).String()
	case "exited":
		return fmt.Sprintf("Exited (%d) %s ago", c.ExitCode, time.Since(c.Finished).Round(time.Second))
	}
	return "Created"
}

func psH(w http.ResponseWriter, r *http.Request, _ []string) {
	all := r.URL.Query().Get("all") == "1" || r.URL.Query().Get("all") == "true"
	d.mu.Lock()
	list := make([]*Container, 0, len(d.conts))
	for _, c := range d.conts {
		list = append(list, c)
	}
	d.mu.Unlock()
	sort.Slice(list, func(i, j int) bool { return list[i].Created.After(list[j].Created) })
	out := []map[string]any{}
	for _, c := range list {
		c.mu.Lock()
		if all || c.Status == "running" {
			out = append(out, map[string]any{"Id": c.ID, "Names": []string{"/" + c.Name}, "Image": c.Image, "ImageID": "",
				"Command": strings.Join(c.Cmd, " "), "Created": c.Created.Unix(), "State": c.Status, "Status": statusText(c),
				"Ports": []any{}, "Labels": map[string]string{"solnix.zone": c.Zone}, "HostConfig": map[string]string{"NetworkMode": "none"},
				"NetworkSettings": map[string]any{"Networks": map[string]any{}}, "Mounts": []any{}})
		}
		c.mu.Unlock()
	}
	jsonOut(w, 200, out)
}

func inspectH(w http.ResponseWriter, r *http.Request, m []string) {
	c := lookup(m[0])
	if c == nil {
		derr(w, 404, "No such container: %s", m[0])
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	ts := func(t time.Time) string {
		if t.IsZero() {
			return "0001-01-01T00:00:00Z"
		}
		return t.Format(time.RFC3339Nano)
	}
	jsonOut(w, 200, map[string]any{
		"Id": c.ID, "Name": "/" + c.Name, "Created": ts(c.Created), "Path": c.Cmd[0], "Args": c.Cmd[1:], "Image": c.Image,
		"State": map[string]any{"Status": c.Status, "Running": c.Status == "running", "Paused": false, "Restarting": false,
			"OOMKilled": false, "Dead": false, "Pid": 0, "ExitCode": c.ExitCode, "Error": "", "StartedAt": ts(c.Started), "FinishedAt": ts(c.Finished)},
		"Config": map[string]any{"Image": c.Image, "Cmd": c.Cmd, "Env": c.Env, "WorkingDir": c.WorkDir, "Tty": false, "OpenStdin": false,
			"AttachStdout": true, "AttachStderr": true, "Labels": map[string]string{"solnix.zone": c.Zone}},
		"HostConfig": map[string]any{"AutoRemove": c.AutoRm, "NetworkMode": "none"},
		"Driver": "zones", "Platform": "illumos", "Mounts": []any{},
		"NetworkSettings": map[string]any{"Networks": map[string]any{}},
	})
}

func waitH(w http.ResponseWriter, r *http.Request, m []string) {
	c := lookup(m[0])
	if c == nil {
		derr(w, 404, "No such container: %s", m[0])
		return
	}
	cond := r.URL.Query().Get("condition")
	c.mu.Lock()
	st, done, removed := c.Status, c.done, c.removed
	c.mu.Unlock()
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(200)
	if f, ok := w.(http.Flusher); ok {
		f.Flush()
	}
	switch {
	case cond == "removed":
		if removed != nil {
			<-removed
		}
	case cond == "next-exit" || st == "running" || st == "created":
		for done == nil { // created: wait for start to make the channel
			time.Sleep(100 * time.Millisecond)
			c.mu.Lock()
			done = c.done
			c.mu.Unlock()
			select {
			case <-r.Context().Done():
				return
			default:
			}
		}
		select {
		case <-done:
		case <-r.Context().Done():
			return
		}
	}
	c.mu.Lock()
	code := c.ExitCode
	c.mu.Unlock()
	json.NewEncoder(w).Encode(map[string]any{"StatusCode": code, "Error": nil})
}

func attachH(w http.ResponseWriter, r *http.Request, m []string) {
	c := lookup(m[0])
	if c == nil {
		derr(w, 404, "No such container: %s", m[0])
		return
	}
	ch := make(chan frame, 1024)
	c.mu.Lock()
	if c.Status == "exited" {
		c.mu.Unlock()
		derr(w, 409, "container %s is not running", c.ID[:12])
		return
	}
	c.subs = append(c.subs, ch)
	c.mu.Unlock()
	conn, rw, err := hijack(w, r)
	if err != nil {
		return
	}
	defer conn.Close()
	for f := range ch {
		if writeFrame(rw, f.stream, f.data) != nil || rw.Flush() != nil {
			c.mu.Lock()
			for i, s := range c.subs {
				if s == ch {
					c.subs = append(c.subs[:i], c.subs[i+1:]...)
					break
				}
			}
			c.mu.Unlock()
			return
		}
	}
	if cw, ok := conn.(interface{ CloseWrite() error }); ok {
		cw.CloseWrite()
	}
}

func logsH(w http.ResponseWriter, r *http.Request, m []string) {
	c := lookup(m[0])
	if c == nil {
		derr(w, 404, "No such container: %s", m[0])
		return
	}
	q := r.URL.Query()
	want := map[string]bool{"stdout": q.Get("stdout") == "1" || q.Get("stdout") == "true", "stderr": q.Get("stderr") == "1" || q.Get("stderr") == "true"}
	if q.Get("follow") == "1" || q.Get("follow") == "true" {
		derr(w, 501, "solnix-dockerd: logs --follow is not implemented yet")
		return
	}
	b, err := os.ReadFile(filepath.Join(c.dir(), "log.jsonl"))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		derr(w, 500, "%v", err)
		return
	}
	w.Header().Set("Content-Type", "application/vnd.docker.multiplexed-stream")
	w.WriteHeader(200)
	for _, ln := range strings.Split(string(b), "\n") {
		if ln == "" {
			continue
		}
		var l logLine
		if json.Unmarshal([]byte(ln), &l) != nil || !want[l.Stream] {
			continue
		}
		s := byte(1)
		if l.Stream == "stderr" {
			s = 2
		}
		writeFrame(w, s, l.Data)
	}
}

func execCreateH(w http.ResponseWriter, r *http.Request, m []string) {
	c := lookup(m[0])
	if c == nil {
		derr(w, 404, "No such container: %s", m[0])
		return
	}
	var req struct {
		Cmd                       []string
		Tty, AttachStdin          bool
		AttachStdout, AttachStderr bool
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req); err != nil {
		derr(w, 400, "invalid JSON: %v", err)
		return
	}
	if req.Tty || req.AttachStdin {
		derr(w, 501, "solnix-dockerd: exec -t/-i is not implemented yet")
		return
	}
	c.mu.Lock()
	st := c.Status
	c.mu.Unlock()
	if st != "running" {
		derr(w, 409, "Container %s is not running", c.ID[:12])
		return
	}
	if len(req.Cmd) == 0 {
		derr(w, 400, "No exec command specified")
		return
	}
	e := &Exec{ID: randID(), CID: c.ID, Cmd: req.Cmd}
	d.mu.Lock()
	d.execs[e.ID] = e
	d.mu.Unlock()
	jsonOut(w, 201, map[string]string{"Id": e.ID})
}

func execStartH(w http.ResponseWriter, r *http.Request, m []string) {
	d.mu.Lock()
	e := d.execs[m[0]]
	d.mu.Unlock()
	if e == nil {
		derr(w, 404, "No such exec instance: %s", m[0])
		return
	}
	c := lookup(e.CID)
	if c == nil {
		derr(w, 404, "No such container: %s", e.CID)
		return
	}
	var req struct{ Detach, Tty bool }
	json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&req)
	cmd := zcmd("zlogin", zloginArgs(c, e.Cmd, c.env(nil))...)
	if req.Detach {
		e.Running = true
		if err := cmd.Start(); err != nil {
			derr(w, 500, "exec: %v", err)
			return
		}
		go func() { err := cmd.Wait(); setExit(e, err) }()
		w.WriteHeader(200)
		return
	}
	conn, rw, err := hijack(w, r)
	if err != nil {
		return
	}
	defer conn.Close()
	var wmu sync.Mutex
	mk := func(s byte) io.Writer {
		return writerFunc(func(p []byte) (int, error) {
			wmu.Lock()
			defer wmu.Unlock()
			if err := writeFrame(rw, s, p); err != nil {
				return 0, err
			}
			return len(p), rw.Flush()
		})
	}
	cmd.Stdout, cmd.Stderr = mk(1), mk(2)
	e.Running = true
	setExit(e, cmd.Run())
}

type writerFunc func([]byte) (int, error)

func (f writerFunc) Write(p []byte) (int, error) { return f(p) }

func setExit(e *Exec, err error) {
	code := 0
	if err != nil {
		var ee *exec.ExitError
		if errors.As(err, &ee) {
			code = ee.ExitCode()
		} else {
			code = 126
		}
	}
	d.mu.Lock()
	e.Running, e.ExitCode = false, code
	d.mu.Unlock()
}

func execInspectH(w http.ResponseWriter, r *http.Request, m []string) {
	d.mu.Lock()
	e := d.execs[m[0]]
	var out map[string]any
	if e != nil {
		out = map[string]any{"ID": e.ID, "ContainerID": e.CID, "Running": e.Running, "ExitCode": e.ExitCode, "Pid": 0,
			"ProcessConfig": map[string]any{"entrypoint": e.Cmd[0], "arguments": e.Cmd[1:], "tty": false}}
	}
	d.mu.Unlock()
	if e == nil {
		derr(w, 404, "No such exec instance: %s", m[0])
		return
	}
	jsonOut(w, 200, out)
}

// ---------- startup: reload state; containers that were running when the daemon died are exited ----------

func reload() {
	ents, _ := os.ReadDir(filepath.Join(*stateDir, "containers"))
	for _, e := range ents {
		b, err := os.ReadFile(filepath.Join(*stateDir, "containers", e.Name(), "state.json"))
		if err != nil {
			continue
		}
		c := &Container{}
		if json.Unmarshal(b, c) != nil || c.ID != e.Name() {
			continue
		}
		c.removed = make(chan struct{})
		if c.Status == "running" || c.Status == "creating" {
			zrun("zoneadm", "-z", c.Zone, "halt")
			c.Status, c.ExitCode, c.Finished = "exited", 255, time.Now().UTC()
			c.save()
		}
		if c.Status == "exited" {
			c.done = make(chan struct{})
			close(c.done)
		}
		d.conts[c.ID] = c
	}
}

func main() {
	flag.Parse()
	if *installEnv == "" {
		log.Fatal("-install-env is required (the solnix brand's install settings, ZONE_MODE=shared)")
	}
	for _, p := range []string{filepath.Join(*stateDir, "containers"), filepath.Join(*stateDir, "zones")} {
		if err := os.MkdirAll(p, 0700); err != nil {
			log.Fatal(err)
		}
	}
	reload()
	if fi, err := os.Lstat(*sockPath); err == nil && fi.Mode()&os.ModeSocket != 0 {
		os.Remove(*sockPath)
	}
	l, err := net.Listen("unix", *sockPath)
	if err != nil {
		log.Fatal(err)
	}
	gid := -1
	if g := os.Getenv("DOCKER_GID"); g != "" {
		gid, _ = strconv.Atoi(g)
	}
	os.Chmod(*sockPath, 0660)
	if gid >= 0 {
		os.Chown(*sockPath, 0, gid)
	}
	log.Printf("solnix-dockerd %s: API %s on %s, state %s, images %s", version, apiVersion, *sockPath, *stateDir, *imagesDir)
	srv := &http.Server{Handler: http.HandlerFunc(serve), ReadHeaderTimeout: 30 * time.Second}
	log.Fatal(srv.Serve(l))
}
