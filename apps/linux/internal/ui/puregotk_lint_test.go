package ui

import (
	"go/ast"
	"go/parser"
	"go/token"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// TestPuregotkSafetyLints enforces repository-wide invariants from §5 P0-3 & postmortem:
//  1. Never pass untyped nil to SetPaintable/SetModel/SetChild/SetTitleWidget/SetExtraChild/SetMenuModel.
//  2. Never pass the address of a function-local variable (&localCB) to Connect*, TimeoutAdd, IdleAdd, or FileDialog async APIs.
//  3. Never invoke Connect* directly inside a for/range loop.
func TestPuregotkSafetyLints(t *testing.T) {
	entries, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	ifaceSetters := map[string]bool{
		"SetPaintable":   true,
		"SetModel":       true,
		"SetChild":       true,
		"SetTitleWidget": true,
		"SetExtraChild":  true,
		"SetMenuModel":   true,
	}
	fset := token.NewFileSet()
	checked := 0
	for _, e := range entries {
		name := e.Name()
		if e.IsDir() || !strings.HasSuffix(name, ".go") || strings.HasSuffix(name, "_test.go") {
			continue
		}
		checked++
		file, err := parser.ParseFile(fset, name, nil, 0)
		if err != nil {
			t.Fatalf("parse %s: %v", name, err)
		}
		for _, decl := range file.Decls {
			fn, ok := decl.(*ast.FuncDecl)
			if !ok || fn.Body == nil {
				continue
			}
			// Collect local variables declared in this function body.
			locals := map[string]bool{}
			ast.Inspect(fn.Body, func(n ast.Node) bool {
				switch x := n.(type) {
				case *ast.AssignStmt:
					if x.Tok == token.DEFINE {
						for _, lhs := range x.Lhs {
							if id, ok := lhs.(*ast.Ident); ok {
								locals[id.Name] = true
							}
						}
					}
				case *ast.DeclStmt:
					if gd, ok := x.Decl.(*ast.GenDecl); ok {
						for _, spec := range gd.Specs {
							if vs, ok := spec.(*ast.ValueSpec); ok {
								for _, nm := range vs.Names {
									locals[nm.Name] = true
								}
							}
						}
					}
				}
				return true
			})

			var checkBlock func(node ast.Node, loopDepth int)
			checkBlock = func(node ast.Node, loopDepth int) {
				if node == nil {
					return
				}
				switch x := node.(type) {
				case *ast.ForStmt:
					checkBlock(x.Init, loopDepth)
					checkBlock(x.Cond, loopDepth)
					checkBlock(x.Post, loopDepth)
					checkBlock(x.Body, loopDepth+1)
					return
				case *ast.RangeStmt:
					checkBlock(x.X, loopDepth)
					checkBlock(x.Body, loopDepth+1)
					return
				case *ast.CallExpr:
					sel, ok := x.Fun.(*ast.SelectorExpr)
					if ok {
						method := sel.Sel.Name
						// Rule 1: forbid untyped nil in GObject interface setters.
						if ifaceSetters[method] && len(x.Args) > 0 {
							if id, isIdent := x.Args[0].(*ast.Ident); isIdent && id.Name == "nil" {
								pos := fset.Position(x.Pos())
								t.Errorf("%s:%d: untyped nil passed to %s (use typed nil pointer)", filepath.Base(pos.Filename), pos.Line, method)
							}
						}
						isConnect := strings.HasPrefix(method, "Connect")
						isGLibTimer := method == "TimeoutAdd" || method == "IdleAdd"
						isFileDialogAsync := method == "Open" || method == "OpenMultiple" || method == "SelectFolder" || method == "Save"
						if isConnect && loopDepth > 0 {
							pos := fset.Position(x.Pos())
							t.Errorf("%s:%d: %s called inside loop (purego maxCB=2000 exhaustion risk)", filepath.Base(pos.Filename), pos.Line, method)
						}
						// Rule 2: forbid &localVar in Connect*, TimeoutAdd, IdleAdd, or FileDialog async calls.
						if isConnect || isGLibTimer || isFileDialogAsync {
							for _, arg := range x.Args {
								if ue, isAddr := arg.(*ast.UnaryExpr); isAddr && ue.Op == token.AND {
									if id, isIdent := ue.X.(*ast.Ident); isIdent && locals[id.Name] {
										pos := fset.Position(x.Pos())
										t.Errorf("%s:%d: GC-unsafe local callback pointer &%s passed to %s", filepath.Base(pos.Filename), pos.Line, id.Name, method)
									}
								}
							}
						}
					}
				}
				ast.Inspect(node, func(child ast.Node) bool {
					if child == node {
						return true
					}
					switch child.(type) {
					case *ast.ForStmt, *ast.RangeStmt, *ast.CallExpr:
						checkBlock(child, loopDepth)
						return false
					}
					return true
				})
			}
			checkBlock(fn.Body, 0)
		}
	}
	if checked < 8 {
		t.Fatalf("expected >=8 UI source files scanned, got %d", checked)
	}
}
