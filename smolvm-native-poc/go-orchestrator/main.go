package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	smol "github.com/smol-machines/smol/sdk/go"
)

const (
	managedLabel = "pi-pocket-go-orchestrator"
	appName      = "pi-go-app"
	dindName     = "pi-go-dind"
)

type paths struct {
	pocDir, rootDir, stateDir, imageDir string
	workspace, piData, pocketData       string
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	for key, value := range map[string]string{
		"SMOLVM_SECCOMP":      "enforce",
		"SMOLVM_LANDLOCK":     "enforce",
		"SMOLVM_EGRESS_FLOOR": "strict",
	} {
		setDefaultEnv(key, value)
	}

	if err := run(ctx, os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string) error {
	if len(args) == 0 {
		return usage()
	}
	p, err := resolvePaths()
	if err != nil {
		return err
	}
	if err := p.prepare(); err != nil {
		return err
	}

	switch args[0] {
	case "build":
		return buildImages(ctx, p)
	case "up":
		return up(ctx, p)
	case "agent":
		return runAgent(ctx, p, args[1:])
	case "dind-test":
		return dindTest(ctx)
	case "status":
		return status(ctx)
	case "down":
		return down(ctx)
	default:
		return usage()
	}
}

func usage() error {
	return errors.New("usage: go run . {build|up|agent [pi-args...]|dind-test|status|down}")
}

func setDefaultEnv(key, value string) {
	if os.Getenv(key) == "" {
		_ = os.Setenv(key, value)
	}
}

func resolvePaths() (paths, error) {
	pocDir := os.Getenv("SMOLVM_NATIVE_POC_DIR")
	if pocDir == "" {
		cwd, err := os.Getwd()
		if err != nil {
			return paths{}, err
		}
		pocDir = cwd
		if filepath.Base(cwd) == "go-orchestrator" {
			pocDir = filepath.Dir(cwd)
		}
	}
	pocDir, err := filepath.Abs(pocDir)
	if err != nil {
		return paths{}, err
	}
	rootDir := filepath.Dir(pocDir)
	stateDir := os.Getenv("SMOLVM_NATIVE_STATE_DIR")
	if stateDir == "" {
		if xdg := os.Getenv("XDG_DATA_HOME"); xdg != "" {
			stateDir = filepath.Join(xdg, "pi-pocket-smolvm")
		} else {
			home, err := os.UserHomeDir()
			if err != nil {
				return paths{}, err
			}
			stateDir = filepath.Join(home, ".local", "share", "pi-pocket-smolvm")
		}
	}
	stateDir, err = filepath.Abs(stateDir)
	if err != nil {
		return paths{}, err
	}
	workspace := os.Getenv("PI_WORKSPACE_DIR")
	if workspace == "" {
		workspace = filepath.Join(rootDir, "workspace")
	}
	workspace, err = filepath.Abs(workspace)
	if err != nil {
		return paths{}, err
	}
	return paths{
		pocDir:     pocDir,
		rootDir:    rootDir,
		stateDir:   stateDir,
		imageDir:   filepath.Join(stateDir, "images"),
		workspace:  workspace,
		piData:     filepath.Join(stateDir, "pi-data"),
		pocketData: filepath.Join(stateDir, "pi-pocket-data"),
	}, nil
}

func (p paths) prepare() error {
	for _, dir := range []string{p.imageDir, p.piData, p.pocketData, p.workspace} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return fmt.Errorf("create %s: %w", dir, err)
		}
	}
	return nil
}

func buildImages(ctx context.Context, p paths) error {
	pocketVersion := envOr("PI_POCKET_VERSION", "0.31.2")
	agentVersion := envOr("PI_AGENT_VERSION", "1.7.0")
	checksum := envOr("PI_AGENT_CHECKSUM", "sha256:42f7ed67e83f727fe51dd2746d50dc45c7d1784159a9518296a282402ac68f4a")
	baseDockerfile := filepath.Join(p.rootDir, "docker", "app.Dockerfile")

	steps := [][]string{
		{"build", "-t", "local/pi-agent:" + agentVersion, "--target", "pi-agent",
			"--build-arg", "PI_VERSION=" + agentVersion, "--build-arg", "PI_CHECKSUM=" + checksum,
			"-f", baseDockerfile, p.rootDir},
		{"build", "-t", "local/pi-pocket:" + pocketVersion, "--target", "pi-pocket",
			"--build-arg", "PI_VERSION=" + agentVersion, "--build-arg", "PI_CHECKSUM=" + checksum,
			"-f", baseDockerfile, p.rootDir},
		{"build", "-t", "local/pi-native-app:latest", "--build-arg", "PI_POCKET_VERSION=" + pocketVersion,
			"-f", filepath.Join(p.pocDir, "app.Dockerfile"), p.pocDir},
		{"build", "-t", "local/pi-native-agent:latest", "--build-arg", "PI_AGENT_VERSION=" + agentVersion,
			"-f", filepath.Join(p.pocDir, "agent.Dockerfile"), p.pocDir},
	}
	for _, args := range steps {
		if err := runCommand(ctx, p.rootDir, "docker", args...); err != nil {
			return err
		}
	}
	for _, item := range []struct{ tag, file string }{
		{"local/pi-native-app:latest", filepath.Join(p.imageDir, "app.tar")},
		{"local/pi-native-agent:latest", filepath.Join(p.imageDir, "agent.tar")},
	} {
		if err := runCommand(ctx, p.rootDir, "docker", "save", item.tag, "-o", item.file); err != nil {
			return err
		}
	}
	return nil
}

func runCommand(ctx context.Context, dir, name string, args ...string) error {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Dir = dir
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("%s %s: %w", name, strings.Join(args, " "), err)
	}
	return nil
}

func up(ctx context.Context, p paths) error {
	appImage := filepath.Join(p.imageDir, "app.tar")
	if !fileExists(appImage) {
		return fmt.Errorf("missing %s; run `go run . build` first", appImage)
	}
	conn := localConnection()
	owner := map[string]string{"managed-by": managedLabel}

	dind, created, err := ensureMachine(ctx, conn, smol.MachineConfig{
		Name:        dindName,
		Image:       "docker:dind",
		Detach:      true,
		Labels:      labels(owner, "dind"),
		DiskVolumes: []string{"/var/lib/docker", "/var/lib/containerd"},
		Resources: smol.ResourceSpec{
			CPUs: 2, MemoryMB: 1024, StorageGB: 20,
			AllowHosts: registryHosts, BlockPrivate: true,
		},
	})
	if err != nil {
		return fmt.Errorf("start DIND machine: %w", err)
	}
	_ = dind
	fmt.Printf("DIND machine %s (%s)\n", dindName, createdOrConnected(created))

	app, created, err := ensureMachine(ctx, conn, smol.MachineConfig{
		Name:   appName,
		Image:  appImage,
		Detach: true,
		Labels: labels(owner, "app"),
		Ports:  []smol.PortSpec{{Host: 8787, Guest: 8787}},
		Mounts: []smol.MountSpec{
			{Source: p.piData, Target: "/home/user/.pi"},
			{Source: p.pocketData, Target: "/home/user/.pi-pocket"},
			{Source: p.workspace, Target: "/workspace"},
		},
		Env: map[string]string{
			"PI_POCKET_GUARD": "off", "PI_POCKET_PORT": "8787",
			"PI_POCKET_DIR":       "/home/user/.pi-pocket",
			"PI_CODING_AGENT_DIR": "/home/user/.pi/agent",
		},
		Workdir: "/workspace",
		Resources: smol.ResourceSpec{
			CPUs: 2, MemoryMB: 3072, StorageGB: 8,
			AllowHosts: appAllowHosts, BlockPrivate: true,
		},
		Credentials: credentials(),
	})
	if err != nil {
		return fmt.Errorf("start app machine: %w", err)
	}
	fmt.Printf("App machine %s (%s)\n", appName, createdOrConnected(created))
	if created {
		if err := waitHTTP(ctx, "http://127.0.0.1:8787", 90*time.Second); err != nil {
			_ = app.Delete(context.Background())
			return fmt.Errorf("Pi Pocket did not become ready: %w", err)
		}
	}
	fmt.Println("Pi Pocket: http://127.0.0.1:8787")
	fmt.Println("Note: this SDK orchestrator does not bridge the DIND socket into the agent VM.")
	return nil
}

func ensureMachine(ctx context.Context, conn *smol.ConnectOptions, cfg smol.MachineConfig) (*smol.Machine, bool, error) {
	if !fileExists(cfg.Image) && filepath.IsAbs(cfg.Image) {
		return nil, false, fmt.Errorf("image archive not found: %s", cfg.Image)
	}
	if cfg.Name != "" {
		machines, err := smol.List(ctx, conn, smol.ListOptions{})
		if err != nil {
			return nil, false, err
		}
		for _, item := range machines {
			if item.Name == cfg.Name {
				m, err := smol.Connect(ctx, cfg.Name, conn)
				return m, false, err
			}
		}
	}
	m, err := smol.Create(ctx, cfg, conn)
	return m, err == nil, err
}

func runAgent(ctx context.Context, p paths, args []string) error {
	if len(args) == 0 {
		return errors.New("the Go SDK has no interactive TTY attach; pass non-interactive Pi arguments, or use `./stack.sh agent` for an interactive session")
	}
	image := filepath.Join(p.imageDir, "agent.tar")
	if !fileExists(image) {
		return fmt.Errorf("missing %s; run `go run . build` first", image)
	}
	conn := localConnection()
	m, err := smol.Create(ctx, smol.MachineConfig{
		Mounts: []smol.MountSpec{
			{Source: p.piData, Target: "/home/user/.pi"},
			{Source: p.workspace, Target: "/workspace", ReadOnly: true},
		},
		Workdir: "/workspace",
		Resources: smol.ResourceSpec{
			CPUs: 1, MemoryMB: 1024, StorageGB: 4,
			AllowHosts: appAllowHosts, BlockPrivate: true,
			AllowPrivate: []string{"192.168.1.10/32"},
		},
		Credentials: credentials(),
	}, conn)
	if err != nil {
		return err
	}
	defer m.Delete(context.Background())

	// Run passes args to the image ENTRYPOINT, which is the Pi wrapper script.
	result, err := m.Run(ctx, image, args, &smol.ExecOptions{
		Workdir: "/workspace",
		Env: map[string]string{
			"PI_CODING_AGENT_DIR": "/home/user/.pi/agent",
		},
	})
	if err != nil {
		return err
	}
	_, _ = io.WriteString(os.Stdout, result.Stdout)
	_, _ = io.WriteString(os.Stderr, result.Stderr)
	return result.AssertSuccess()
}

func dindTest(ctx context.Context) error {
	conn := localConnection()
	m, err := smol.Connect(ctx, dindName, conn)
	if err != nil {
		return fmt.Errorf("connect to %s; run `go run . up` first: %w", dindName, err)
	}
	deadline := time.Now().Add(45 * time.Second)
	for {
		result, execErr := m.Exec(ctx, []string{"docker", "info"}, &smol.ExecOptions{Timeout: 5 * time.Second})
		if execErr == nil && result.ExitCode == 0 {
			break
		}
		if time.Now().After(deadline) {
			if execErr != nil {
				return fmt.Errorf("wait for DIND: %w", execErr)
			}
			return fmt.Errorf("DIND did not become ready: %s", result.Stderr)
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(time.Second):
		}
	}
	for _, command := range [][]string{
		{"docker", "info"},
		{"docker", "run", "--rm", "alpine:latest", "echo", "nested-docker-ok"},
	} {
		result, err := m.Exec(ctx, command, nil)
		if err != nil {
			return err
		}
		fmt.Print(result.Stdout)
		if err := result.AssertSuccess(); err != nil {
			return err
		}
	}
	return nil
}

func status(ctx context.Context) error {
	machines, err := smol.List(ctx, localConnection(), smol.ListOptions{Labels: map[string]string{"managed-by": managedLabel}})
	if err != nil {
		return err
	}
	if len(machines) == 0 {
		fmt.Println("No Go-orchestrated machines.")
		return nil
	}
	for _, machine := range machines {
		fmt.Printf("%-24s %-10s %s\n", machine.Name, machine.State, machine.Image)
	}
	return nil
}

func down(ctx context.Context) error {
	machines, err := smol.List(ctx, localConnection(), smol.ListOptions{Labels: map[string]string{"managed-by": managedLabel}})
	if err != nil {
		return err
	}
	for _, item := range machines {
		m, err := smol.Connect(ctx, item.Name, localConnection())
		if err != nil {
			return fmt.Errorf("connect %s for deletion: %w", item.Name, err)
		}
		if err := m.Delete(ctx); err != nil {
			return fmt.Errorf("delete %s: %w", item.Name, err)
		}
		fmt.Println("Deleted", item.Name)
	}
	return nil
}

func waitHTTP(ctx context.Context, url string, timeout time.Duration) error {
	deadline := time.Now().Add(timeout)
	client := &http.Client{Timeout: 3 * time.Second}
	for time.Now().Before(deadline) {
		req, _ := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
		resp, err := client.Do(req)
		if err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode < 500 {
				return nil
			}
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(time.Second):
		}
	}
	return fmt.Errorf("timed out waiting for %s", url)
}

func credentials() []smol.CredentialSpec {
	var out []smol.CredentialSpec
	for _, c := range []struct{ name, env, host, setHeader string }{
		{"typesafe", "TYPESAFE_API_KEY", "api.typesafe.ai", ""},
		{"github", "GITHUB_AUTH", "github.com", "authorization"},
		{"gogs", "GOGS_AUTH", "git.home.leonhardt.co.nz", "authorization"},
	} {
		value := os.Getenv(c.env)
		if value == "" {
			continue
		}
		out = append(out, smol.CredentialSpec{
			Name: c.name, EnvVar: c.env, Hosts: []string{c.host},
			Value: value, SetHeader: c.setHeader,
		})
	}
	return out
}

func labels(base map[string]string, component string) map[string]string {
	out := make(map[string]string, len(base)+1)
	for key, value := range base {
		out[key] = value
	}
	out["component"] = component
	return out
}

func createdOrConnected(created bool) string {
	if created {
		return "created"
	}
	return "reused"
}

func localConnection() *smol.ConnectOptions {
	return &smol.ConnectOptions{Target: smol.TargetLocal, NoSignalHandling: true}
}

func envOr(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}

func fileExists(path string) bool {
	if path == "" {
		return true
	}
	info, err := os.Stat(path)
	return err == nil && !info.IsDir()
}

var appAllowHosts = []string{
	"radius.earendil.com", "radius.pi.dev", "pi.dev",
	"api.individual.githubcopilot.com", "api.githubcopilot.com", "api.typesafe.ai",
	"github.com", "github.githubassets.com", "raw.githubusercontent.com", "api.github.com",
	"git.home.leonhardt.co.nz", "registry.npmjs.org", "pypi.org", "files.pythonhosted.org",
	"proxy.golang.org", "storage.googleapis.com",
}

var registryHosts = []string{
	"registry-1.docker.io", "auth.docker.io",
	"production.cloudflare.docker.com", "production.cloudfront.docker.com",
}
