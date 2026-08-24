package main

import (
	"bufio"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const pageSize = 4096

var held [][]byte

func main() {
	log.SetFlags(0)
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}

	var err error
	switch os.Args[1] {
	case "anon":
		err = runAnon(os.Args[2:])
	case "file-read":
		err = runFileRead(os.Args[2:])
	case "mixed":
		err = runMixed(os.Args[2:])
	case "parent":
		err = runParent(os.Args[2:])
	case "worker":
		err = runWorker(os.Args[2:])
	case "help", "-h", "--help":
		usage()
	default:
		err = fmt.Errorf("unknown mode %q", os.Args[1])
	}
	if err != nil {
		log.Printf("error: %v", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprintln(os.Stderr, `memory-lab modes:
  anon      [--total=400Mi] [--step=10Mi] [--interval=500ms] [--hold]
  file-read [--file=/data/test.bin] [--size=1Gi] [--hold]
  mixed     [--anon=300Mi] [--file-size=300Mi] [--file=/data/test.bin]
            [--step=10Mi] [--interval=500ms] [--hold]
  parent    [--workers=A:40Mi,B:80Mi] [--grow=B] [--step=8Mi]
  worker    internal child-process mode`)
}

type sizeValue struct {
	n int64
}

func (s *sizeValue) String() string { return formatBytes(s.n) }
func (s *sizeValue) Set(v string) error {
	n, err := parseSize(v)
	if err != nil {
		return err
	}
	s.n = n
	return nil
}

func sizeFlag(fs *flag.FlagSet, name, value, usage string) *sizeValue {
	v := &sizeValue{}
	if err := v.Set(value); err != nil {
		panic(err)
	}
	fs.Var(v, name, usage)
	return v
}

func parseSize(v string) (int64, error) {
	s := strings.TrimSpace(v)
	if s == "" {
		return 0, errors.New("size is empty")
	}
	units := []struct {
		suffix string
		mult   int64
	}{
		{"Ti", 1 << 40}, {"Gi", 1 << 30}, {"Mi", 1 << 20}, {"Ki", 1 << 10},
		{"TB", 1_000_000_000_000}, {"GB", 1_000_000_000}, {"MB", 1_000_000}, {"KB", 1_000},
		{"B", 1},
	}
	for _, unit := range units {
		if strings.HasSuffix(s, unit.suffix) {
			n, err := strconv.ParseFloat(strings.TrimSpace(strings.TrimSuffix(s, unit.suffix)), 64)
			if err != nil || n < 0 {
				return 0, fmt.Errorf("invalid size %q", v)
			}
			return int64(n * float64(unit.mult)), nil
		}
	}
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < 0 {
		return 0, fmt.Errorf("invalid size %q (use e.g. 128Mi)", v)
	}
	return n, nil
}

func runAnon(args []string) error {
	fs := flag.NewFlagSet("anon", flag.ContinueOnError)
	total := sizeFlag(fs, "total", "0", "total allocation; zero means grow until killed")
	step := sizeFlag(fs, "step", "10Mi", "allocation step")
	interval := fs.Duration("interval", 500*time.Millisecond, "delay between steps")
	hold := fs.Bool("hold", false, "stay alive after reaching total")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if step.n <= 0 {
		return errors.New("--step must be greater than zero")
	}
	_, err := allocateAnon("main", total.n, step.n, *interval, *hold)
	return err
}

func allocateAnon(label string, total, step int64, interval time.Duration, hold bool) (int64, error) {
	var allocated int64
	logState(label, allocated)
	for total == 0 || allocated < total {
		n := step
		if total > 0 && allocated+n > total {
			n = total - allocated
		}
		if n > int64(^uint(0)>>1) {
			return allocated, fmt.Errorf("allocation step is too large: %d", n)
		}
		block := make([]byte, int(n))
		for i := 0; i < len(block); i += pageSize {
			block[i] = byte(i)
		}
		if len(block) > 0 {
			block[len(block)-1] = 1
		}
		held = append(held, block)
		allocated += n
		logState(label, allocated)
		if total == 0 || allocated < total {
			time.Sleep(interval)
		}
	}
	if hold {
		log.Printf("%s allocation complete; holding memory", label)
		waitForSignal()
	}
	return allocated, nil
}

func runFileRead(args []string) error {
	fs := flag.NewFlagSet("file-read", flag.ContinueOnError)
	path := fs.String("file", "/data/test.bin", "file path")
	size := sizeFlag(fs, "size", "1Gi", "file size")
	hold := fs.Bool("hold", false, "stay alive after reading")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if err := cacheFile(*path, size.n); err != nil {
		return err
	}
	if *hold {
		log.Printf("file-read complete; holding process (the kernel may reclaim cache at any time)")
		waitForSignal()
	}
	return nil
}

func cacheFile(path string, size int64) error {
	if size <= 0 {
		return errors.New("--size must be greater than zero")
	}
	if err := os.MkdirAll(parentDir(path), 0o755); err != nil {
		return fmt.Errorf("create parent directory: %w", err)
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR|os.O_TRUNC, 0o644)
	if err != nil {
		return fmt.Errorf("create %s: %w", path, err)
	}
	defer f.Close()

	// A small reusable buffer avoids turning the file size into an anonymous Go heap.
	buf := make([]byte, 1<<20)
	for i := range buf {
		buf[i] = byte(i)
	}
	written := int64(0)
	for written < size {
		n := int64(len(buf))
		if size-written < n {
			n = size - written
		}
		count, writeErr := f.Write(buf[:n])
		written += int64(count)
		if writeErr != nil {
			return fmt.Errorf("write %s: %w", path, writeErr)
		}
	}
	if err := f.Sync(); err != nil {
		return fmt.Errorf("sync %s: %w", path, err)
	}
	if _, err := f.Seek(0, io.SeekStart); err != nil {
		return fmt.Errorf("rewind %s: %w", path, err)
	}
	read := int64(0)
	for {
		n, readErr := f.Read(buf)
		read += int64(n)
		if errors.Is(readErr, io.EOF) {
			break
		}
		if readErr != nil {
			return fmt.Errorf("read %s: %w", path, readErr)
		}
	}
	log.Printf("time=%s pid=%d file=%s bytes=%d (%s) rss=%s", timestamp(), os.Getpid(), path, read, formatBytes(read), rss())
	return nil
}

func parentDir(path string) string {
	i := strings.LastIndexByte(path, '/')
	if i <= 0 {
		return "."
	}
	return path[:i]
}

func runMixed(args []string) error {
	fs := flag.NewFlagSet("mixed", flag.ContinueOnError)
	anon := sizeFlag(fs, "anon", "300Mi", "anonymous allocation")
	fileSize := sizeFlag(fs, "file-size", "300Mi", "file/page-cache size")
	path := fs.String("file", "/data/test.bin", "file path")
	step := sizeFlag(fs, "step", "10Mi", "anonymous allocation step")
	interval := fs.Duration("interval", 500*time.Millisecond, "delay between anonymous steps")
	hold := fs.Bool("hold", true, "stay alive after reaching target")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if err := cacheFile(*path, fileSize.n); err != nil {
		return err
	}
	_, err := allocateAnon("mixed-anon", anon.n, step.n, *interval, *hold)
	return err
}

type workerSpec struct {
	name string
	size int64
}

func parseWorkers(v string) ([]workerSpec, error) {
	var specs []workerSpec
	for _, item := range strings.Split(v, ",") {
		parts := strings.SplitN(item, ":", 2)
		if len(parts) != 2 || strings.TrimSpace(parts[0]) == "" {
			return nil, fmt.Errorf("invalid worker %q; use NAME:SIZE", item)
		}
		n, err := parseSize(parts[1])
		if err != nil || n <= 0 {
			return nil, fmt.Errorf("invalid worker %q", item)
		}
		specs = append(specs, workerSpec{name: parts[0], size: n})
	}
	return specs, nil
}

func runParent(args []string) error {
	fs := flag.NewFlagSet("parent", flag.ContinueOnError)
	workers := fs.String("workers", "A:40Mi,B:80Mi", "comma-separated NAME:SIZE workers")
	grow := fs.String("grow", "", "worker that continues growing after its initial allocation")
	step := sizeFlag(fs, "step", "8Mi", "growth step")
	interval := fs.Duration("interval", 500*time.Millisecond, "growth interval")
	if err := fs.Parse(args); err != nil {
		return err
	}
	specs, err := parseWorkers(*workers)
	if err != nil {
		return err
	}
	type child struct {
		name string
		cmd  *exec.Cmd
	}
	children := make([]child, 0, len(specs))
	for _, spec := range specs {
		childArgs := []string{"worker", "--name=" + spec.name, "--initial=" + strconv.FormatInt(spec.size, 10), "--step=" + strconv.FormatInt(step.n, 10), "--interval=" + interval.String()}
		if spec.name == *grow {
			childArgs = append(childArgs, "--grow")
		}
		cmd := exec.Command(os.Args[0], childArgs...)
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr
		if err := cmd.Start(); err != nil {
			return fmt.Errorf("start worker %s: %w", spec.name, err)
		}
		log.Printf("time=%s parent_pid=%d started worker=%s pid=%d initial=%s grow=%t", timestamp(), os.Getpid(), spec.name, cmd.Process.Pid, formatBytes(spec.size), spec.name == *grow)
		children = append(children, child{name: spec.name, cmd: cmd})
	}
	exits := make(chan string, len(children))
	for _, c := range children {
		go func(c child) {
			err := c.cmd.Wait()
			exits <- describeExit(c.name, err)
		}(c)
	}
	log.Printf("parent pid=%d remains alive even if a worker exits", os.Getpid())
	for {
		log.Print(<-exits)
	}
}

func describeExit(name string, err error) string {
	if err == nil {
		return fmt.Sprintf("worker=%s exited successfully", name)
	}
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) {
		if status, ok := exitErr.Sys().(syscall.WaitStatus); ok {
			if status.Signaled() {
				return fmt.Sprintf("worker=%s was killed by signal=%s (userspace cannot prove why)", name, status.Signal())
			}
			return fmt.Sprintf("worker=%s exited code=%d", name, status.ExitStatus())
		}
	}
	return fmt.Sprintf("worker=%s wait error=%v", name, err)
}

func runWorker(args []string) error {
	fs := flag.NewFlagSet("worker", flag.ContinueOnError)
	name := fs.String("name", "worker", "worker name")
	initial := sizeFlag(fs, "initial", "32Mi", "initial allocation")
	step := sizeFlag(fs, "step", "8Mi", "growth step")
	interval := fs.Duration("interval", 500*time.Millisecond, "growth interval")
	grow := fs.Bool("grow", false, "continue growing until killed")
	if err := fs.Parse(args); err != nil {
		return err
	}
	log.Printf("time=%s worker=%s pid=%d oom_score=%s oom_score_adj=%s", timestamp(), *name, os.Getpid(), procValue("oom_score"), procValue("oom_score_adj"))
	if _, err := allocateAnon(*name, initial.n, step.n, *interval, false); err != nil {
		return err
	}
	if *grow {
		_, err := allocateAnon(*name, 0, step.n, *interval, false)
		return err
	}
	log.Printf("worker=%s allocation complete; holding memory", *name)
	waitForSignal()
	return nil
}

func waitForSignal() {
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGINT, syscall.SIGTERM)
	sig := <-signals
	log.Printf("received signal=%s; exiting", sig)
}

func logState(label string, allocated int64) {
	log.Printf("time=%s label=%s pid=%d allocated=%d allocated_human=%s rss=%s", timestamp(), label, os.Getpid(), allocated, formatBytes(allocated), rss())
}

func timestamp() string { return time.Now().UTC().Format(time.RFC3339Nano) }

func rss() string {
	f, err := os.Open("/proc/self/status")
	if err != nil {
		return "unavailable"
	}
	defer f.Close()
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		if strings.HasPrefix(scanner.Text(), "VmRSS:") {
			return strings.TrimSpace(strings.TrimPrefix(scanner.Text(), "VmRSS:"))
		}
	}
	return "unavailable"
}

func procValue(name string) string {
	b, err := os.ReadFile("/proc/self/" + name)
	if err != nil {
		return "unavailable"
	}
	return strings.TrimSpace(string(b))
}

func formatBytes(n int64) string {
	const (
		ki = int64(1 << 10)
		mi = int64(1 << 20)
		gi = int64(1 << 30)
	)
	switch {
	case n >= gi:
		return fmt.Sprintf("%.2fGi", float64(n)/float64(gi))
	case n >= mi:
		return fmt.Sprintf("%.2fMi", float64(n)/float64(mi))
	case n >= ki:
		return fmt.Sprintf("%.2fKi", float64(n)/float64(ki))
	default:
		return fmt.Sprintf("%dB", n)
	}
}
