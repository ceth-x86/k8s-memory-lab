package main

import "testing"

func TestParseSize(t *testing.T) {
	tests := []struct {
		input string
		want  int64
	}{
		{"128Mi", 128 << 20},
		{"1Gi", 1 << 30},
		{"1.5Mi", 1572864},
		{"4096", 4096},
	}
	for _, tt := range tests {
		t.Run(tt.input, func(t *testing.T) {
			got, err := parseSize(tt.input)
			if err != nil {
				t.Fatalf("parseSize(%q): %v", tt.input, err)
			}
			if got != tt.want {
				t.Fatalf("parseSize(%q)=%d, want %d", tt.input, got, tt.want)
			}
		})
	}
}

func TestParseSizeRejectsInvalid(t *testing.T) {
	for _, input := range []string{"", "wat", "-1Mi"} {
		if _, err := parseSize(input); err == nil {
			t.Fatalf("parseSize(%q) unexpectedly succeeded", input)
		}
	}
}
