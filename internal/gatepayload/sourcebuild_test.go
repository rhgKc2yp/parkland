package gatepayload

import (
	"bytes"
	"debug/elf"
	"errors"
	"io/fs"
	"os"
	"runtime"
	"testing"
)

// The offline build runs this after staging its payload (or deliberately
// omitting it), before compiling the GUI. Normal unit tests need no payload.
func TestEmbeddedBuildPayload(t *testing.T) {
	want := os.Getenv("PARKLAND_EXPECT_GATE")
	if want == "" {
		t.Skip("only checked by the source build")
	}
	p, err := Embedded()
	if want == "none" {
		if !errors.Is(err, ErrNone) {
			t.Fatalf("expected no carried Gate payload, got %v", err)
		}
		return
	}
	if err != nil {
		t.Fatal(err)
	}
	if got := Version(p); got != want {
		t.Fatalf("Gate version = %q, want %q", got, want)
	}
	machine, ok := map[string]elf.Machine{"amd64": elf.EM_X86_64, "arm64": elf.EM_AARCH64}[runtime.GOARCH]
	if !ok {
		t.Fatalf("unexpected architecture %s", runtime.GOARCH)
	}
	for _, name := range []string{"bin/gate", "lib/libgate.so"} {
		b, err := fs.ReadFile(p, name)
		if err != nil {
			t.Fatal(err)
		}
		f, err := elf.NewFile(bytes.NewReader(b))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if f.Machine != machine || f.Class != elf.ELFCLASS64 {
			t.Errorf("%s: ELF machine/class = %v/%v", name, f.Machine, f.Class)
		}
		if name == "lib/libgate.so" && f.Type != elf.ET_DYN {
			t.Errorf("%s: not a shared object", name)
		}
		if name == "bin/gate" {
			for _, prog := range f.Progs {
				if prog.Type == elf.PT_INTERP {
					t.Errorf("%s: expected a static executable", name)
				}
			}
		}
		f.Close()
	}
	for _, name := range []string{"share/fish/vendor_functions.d/fish_command_not_found.fish", "LICENSE"} {
		if _, err := fs.Stat(p, name); err != nil {
			t.Error(err)
		}
	}
}
