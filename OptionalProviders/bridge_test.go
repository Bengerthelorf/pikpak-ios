package main

import (
	"strings"
	"testing"
)

func TestCatalogWithoutQueries(t *testing.T) {
	row, err := run(request{Operation: "catalog"})
	if err != nil {
		t.Fatal(err)
	}
	entries := row.(map[string]string)
	if len(entries) != 32 || entries["Gfriends"] == "" {
		t.Fatalf("unexpected registry: %v", entries)
	}
	for name, host := range entries {
		if name == "" || host == "" || strings.Contains(host, "/") {
			t.Fatal("invalid registry entry")
		}
	}
}

func TestRejectUnknownProvider(t *testing.T) {
	_, err := run(request{Operation: "details", Provider: "__absent", Value: "movie"})
	if err == nil {
		t.Fatal("unexpected success")
	}
}
