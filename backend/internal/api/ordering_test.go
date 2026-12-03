package api

import (
	"fmt"
	"sort"
	"testing"
)

// Item 6 - teste funcional de ordenação: soltar cards repetidamente no MESMO lugar (logo abaixo do 1º card),
// como faz o app (ponto médio entre os vizinhos). Sem rebalanceamento, a distância entre posições cai pela
// metade a cada vez e, por volta da 40ª, o numeric(24,10) arredonda e dois cards ficam com a mesma posição:
// a ordem passa a "pular" entre recargas.
func TestRepeatedDropsKeepOrder(t *testing.T) {
	e := newEnv(t)
	id, tok, _ := e.newBoard("Ordenação")
	col := e.columns(tok)[0]["id"].(string)
	type c struct {
		id    string
		pos   float64
		ver   float64
		title string
	}
	list := func() []c {
		out := []c{}
		for _, x := range e.cards(tok) {
			if x["column_id"] == col {
				out = append(out, c{x["id"].(string), x["position"].(float64), x["version"].(float64), x["title"].(string)})
			}
		}
		sort.SliceStable(out, func(i, j int) bool { return out[i].pos < out[j].pos })
		return out
	}
	mk := func(title string) M {
		st, card, _ := e.do("POST", "/boards/"+id+"/cards", M{"column_id": col, "title": title}, tok)
		eq(t, st, 201, "criar "+title)
		return card
	}
	mk("primeiro")
	mk("último")
	want := []string{"primeiro", "último"}
	for i := 0; i < 60; i++ {
		title := fmt.Sprintf("solto %02d", i)
		card := mk(title)
		cur := list()
		// o app calcula o ponto médio entre o 1º card e o seguinte (índice 1), ignorando o próprio card
		others := []c{}
		for _, x := range cur {
			if x.id != card["id"] {
				others = append(others, x)
			}
		}
		pos := (others[0].pos + others[1].pos) / 2
		st, _, _ := e.do("POST", "/boards/"+id+"/cards/"+card["id"].(string)+"/move", M{"column_id": col, "position": pos, "version": card["version"]}, tok)
		eq(t, st, 200, "mover "+title)
		want = append([]string{want[0], title}, want[1:]...)
	}
	got := list()
	for i := range got {
		if got[i].title != want[i] {
			t.Fatalf("ordem quebrada na posição %d: obtido %q, esperado %q", i, got[i].title, want[i])
		}
		if i > 0 && got[i].pos-got[i-1].pos < 1e-6 {
			t.Fatalf("posições coladas entre %q e %q: %.12f / %.12f", got[i-1].title, got[i].title, got[i-1].pos, got[i].pos)
		}
	}
}
