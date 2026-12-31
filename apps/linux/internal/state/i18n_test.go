package state

import "testing"

func TestSetLanguageOverrideAndTr(t *testing.T) {
	t.Cleanup(func() {
		SetLanguageOverride("")
	})

	if got := NormalizeUILanguage("en-US"); got != "en" {
		t.Fatalf("expected en for en-US, got %q", got)
	}
	if got := NormalizeUILanguage("zh_CN"); got != "zh-Hans" {
		t.Fatalf("expected zh-Hans for zh_CN, got %q", got)
	}
	if got := NormalizeUILanguage("zh-Hant"); got != "" {
		t.Fatalf("expected empty system fallback for zh-Hant, got %q", got)
	}
	if got := NormalizeUILanguage("system"); got != "" {
		t.Fatalf("expected empty system fallback for system, got %q", got)
	}

	SetLanguageOverride("zh-Hans")
	if got := LanguageOverride(); got != "zh-Hans" {
		t.Fatalf("expected override zh-Hans, got %q", got)
	}
	if got := Tr("settings.language", "Language"); got != "语言" {
		t.Fatalf("expected zh-Hans settings.language=语言, got %q", got)
	}

	SetLanguageOverride("en")
	if got := LanguageOverride(); got != "en" {
		t.Fatalf("expected override en, got %q", got)
	}
	if got := Tr("settings.language", "fallback"); got != "Language" {
		t.Fatalf("expected en settings.language=Language, got %q", got)
	}
	if got := Tr("settings.languageChineseSimplified", "fallback"); got != "简体中文" {
		t.Fatalf("expected autonym 简体中文, got %q", got)
	}

	t.Setenv("LANGUAGE", "zh_CN:en")
	SetLanguageOverride("system")
	if got := LanguageOverride(); got != "" {
		t.Fatalf("expected cleared override for system, got %q", got)
	}
	if got := Tr("settings.language", "Language"); got != "语言" {
		t.Fatalf("expected system fallback to env LANGUAGE=zh_CN -> 语言, got %q", got)
	}
}
