package main

import (
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func setup(t *testing.T) {
	t.Helper()
	*dataDirFlag = t.TempDir()
	*tokenFlag = "test-token"
	if err := os.MkdirAll(filepath.Join(*dataDirFlag, "backups"), 0700); err != nil {
		t.Fatal(err)
	}
}

func request(method, path, body, token, etag string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, bytes.NewBufferString(body))
	req.Header.Set("Authorization", "Bearer "+token)
	if etag != "" {
		if method == http.MethodGet {
			req.Header.Set("If-None-Match", etag)
		} else if etag == "*" {
			req.Header.Set("If-None-Match", etag)
		} else {
			req.Header.Set("If-Match", etag)
		}
	}
	recorder := httptest.NewRecorder()
	handler := handleSync
	if path == "/api/v1/ping" {
		handler = handlePing
	}
	if path == "/api/v1/sync/knowledge" {
		handler = handleKnowledgeSync
	}
	authMiddleware(handler)(recorder, req)
	return recorder
}

func TestKnowledgeChannelKeepsSeparateRevisionsAndSurvivesLegacyWrites(t *testing.T) {
	setup(t)
	const regular = "/api/v1/sync"
	const knowledge = "/api/v1/sync/knowledge"
	const token = "test-token"
	ping := request("GET", "/api/v1/ping", "", token, "")
	if !strings.Contains(ping.Body.String(), `"capabilities":["knowledge"]`) {
		t.Fatal(ping.Body.String())
	}
	first := `{"schemaVersion":2,"papers":[{"id":"k","type":"knowledge","knowledgeNodes":[{"id":"n","content":"原文"}]}],"syncTombstones":[{"id":"gone","type":"knowledgeNode","parentPaperId":"k","deleteVersion":{"win":1}}]}`
	if result := request("POST", knowledge, first, token, "*"); result.Code != http.StatusOK {
		t.Fatal(result.Code, result.Body.String())
	}
	if result := request("POST", knowledge, first, token, "*"); result.Code != http.StatusPreconditionFailed {
		t.Fatal(result.Code, result.Body.String())
	}
	original := request("GET", knowledge, "", token, "")
	tag := original.Header().Get("ETag")
	for _, title := range []string{"legacy", "legacy update"} {
		if result := request("POST", regular, `{"papers":[{"id":"old","title":"`+title+`"}]}`, token, ""); result.Code != http.StatusOK {
			t.Fatal(result.Code, result.Body.String())
		}
	}
	if result := request("GET", knowledge, "", token, tag); result.Code != http.StatusNotModified {
		t.Fatal(result.Code, result.Body.String())
	}
	current := request("GET", knowledge, "", token, "")
	if current.Body.String() != original.Body.String() || !strings.Contains(current.Body.String(), "deleteVersion") {
		t.Fatal(current.Body.String())
	}
	if result := request("POST", regular, first, token, ""); result.Code != http.StatusBadRequest {
		t.Fatal(result.Code, result.Body.String())
	}
	if result := request("POST", knowledge, `{"schemaVersion":2,"papers":[{"id":"old","type":"todo"}]}`, token, tag); result.Code != http.StatusBadRequest {
		t.Fatal(result.Code, result.Body.String())
	}
	second := strings.Replace(first, "原文", "更新后的原文", 1)
	if result := request("POST", knowledge, second, token, tag); result.Code != http.StatusOK {
		t.Fatal(result.Code, result.Body.String())
	}
	if result := request("POST", knowledge, first, token, tag); result.Code != http.StatusPreconditionFailed {
		t.Fatal(result.Code, result.Body.String())
	}
}

func TestInvalidKnowledgeDataPreservesValidDocument(t *testing.T) {
	setup(t)
	const path = "/api/v1/sync/knowledge"
	const token = "test-token"
	const initial = `{"schemaVersion":2,"papers":[{"id":"k","type":"knowledge","knowledgeNodes":[{"id":"n","futureField":{"keep":true}}]}]}`
	if result := request("POST", path, initial, token, "*"); result.Code != http.StatusOK {
		t.Fatal(result.Code, result.Body.String())
	}
	original := request("GET", path, "", token, "")
	tag := original.Header().Get("ETag")
	for _, invalid := range []string{
		`{"schemaVersion":2,"papers":[{"id":"k","type":"knowledge","knowledgeNodes":null}]}`,
		`{"schemaVersion":2,"papers":[{"id":"k","type":"knowledge","knowledgeNodes":{}}]}`,
		`{"schemaVersion":2,"papers":[{"id":"k","type":"knowledge","knowledgeNodes":[{}]}]}`,
		`{"schemaVersion":2,"papers":[{"id":"k","type":"knowledge","knowledgeNodes":[{"id":"n"},{"id":"n"}]}]}`,
		`{"schemaVersion":2,"papers":[],"syncTombstones":[{"id":"n","type":"knowledgeNode"}]}`,
	} {
		if result := request("POST", path, invalid, token, tag); result.Code != http.StatusBadRequest {
			t.Fatal(invalid, result.Code, result.Body.String())
		}
	}
	current := request("GET", path, "", token, "")
	if current.Header().Get("ETag") != tag || current.Body.String() != original.Body.String() ||
		!strings.Contains(current.Body.String(), `"futureField":{"keep":true}`) {
		t.Fatal(current.Body.String())
	}
}

func TestPingRequiresCorrectAuthentication(t *testing.T) {
	setup(t)
	if got := request("GET", "/api/v1/ping", "", "wrong", "").Code; got != http.StatusUnauthorized {
		t.Fatal(got)
	}
	if got := request("GET", "/api/v1/ping", "", "test-token", "").Code; got != http.StatusOK {
		t.Fatal(got)
	}
}

func TestInvalidPayloadAndStaleWritesPreserveExistingData(t *testing.T) {
	setup(t)
	initial := `{"papers":[{"id":"p","content":"first"}],"syncWebDavPassword":"private"}`
	if got := request("POST", "/api/v1/sync", initial, "test-token", "").Code; got != 200 {
		t.Fatal(got)
	}
	first := request("GET", "/api/v1/sync", "", "test-token", "")
	if strings.Contains(first.Body.String(), "private") {
		t.Fatal("credentials retained")
	}
	etag := first.Header().Get("ETag")
	if etag == "" {
		t.Fatal("missing revision")
	}
	unchanged := request("GET", "/api/v1/sync", "", "test-token", etag)
	if unchanged.Code != 304 || unchanged.Body.Len() != 0 || unchanged.Header().Get("ETag") != etag {
		t.Fatal("expected empty 304 with current ETag")
	}
	if got := request("POST", "/api/v1/sync", `{"papers":[{"id":"p","content":"new"}]}`, "test-token", etag).Code; got != 200 {
		t.Fatal(got)
	}
	if got := request("POST", "/api/v1/sync", initial, "test-token", etag).Code; got != 412 {
		t.Fatal(got)
	}
	if got := request("POST", "/api/v1/sync", `{}`, "test-token", "").Code; got != 400 {
		t.Fatal(got)
	}
	current := request("GET", "/api/v1/sync", "", "test-token", "")
	if !strings.Contains(current.Body.String(), "new") {
		t.Fatal(current.Body.String())
	}
}

func TestRapidWritesKeepDistinctBackups(t *testing.T) {
	setup(t)
	for i := 0; i < 6; i++ {
		if got := request("POST", "/api/v1/sync", `{"papers":[]}`, "test-token", "").Code; got != 200 {
			t.Fatal(got)
		}
	}
	files, err := os.ReadDir(filepath.Join(*dataDirFlag, "backups"))
	if err != nil || len(files) != 5 {
		t.Fatalf("backups=%d, err=%v", len(files), err)
	}
}
