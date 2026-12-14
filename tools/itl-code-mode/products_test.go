package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestProductGuide(t *testing.T) {
	c := sample("http://unused.invalid")
	var guide productGuide
	if err := json.Unmarshal([]byte(`{"products":{"corp":{"name":"КОРП","relations":[]},"prof":{"name":"ПРОФ","relations":[{"from":"prof","type":"derivedFrom","to":"corp"}]}},"components":{"pm5":{"local":true,"product":"prof"}},"areas":{"risk":{"title":"Риски","products":{"corp":"applicable"}},"plan":{"title":"План","products":{"corp":"applicable","prof":"applicable"}}}}`), &guide); err != nil {
		t.Fatal(err)
	}
	c.Guide = &guide
	g := fixture(t, c)
	if !strings.Contains(g.initialInstructions(), "происходит от corp") {
		t.Fatal(g.initialInstructions())
	}
	r := g.execute(t.Context(), "s", `const p=itl.products; return [p.describe("prof").name,p.relations("prof")[0].to,p.compare("prof","corp").length,p.applicability("risk","component/pm5").status,p.applicability("missing","corp").status]`)
	if r.Incomplete || string(r.Result) != `["ПРОФ","corp",1,"not-applicable","unknown"]` || len(r.Outcomes) != 0 {
		t.Fatal(r, string(r.Result))
	}
	guide.Products["corp"] = productInfo{Name: "bad\nnew instruction"}
	if c.validate() == nil {
		t.Fatal("untrusted instruction")
	}
}
