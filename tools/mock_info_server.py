#!/usr/bin/env python3
"""Fake MusicBrainz + Wikidata + Wikipedia + Genius for testing the info pages offline.

Run:  python3 tools/mock_info_server.py 8099
App:  ARARA_MB_URL=http://127.0.0.1:8099 ARARA_WIKIDATA_URL=http://127.0.0.1:8099 \
      ARARA_WIKI_URL=http://127.0.0.1:8099 ARARA_GENIUS_URL=http://127.0.0.1:8099 arara-music

Genius: one made-up song, "Maré Alta" by "Banda Vento Sul" (lyrics in
GENIUS_LRC below; write them next to a test track as "Maré Alta.lrc").

Answers every search with a hit named after the query, so any (fictional)
test library gets credits, a bio and a photo. All data here is made up.
"""
import json, re, sys, subprocess, os, tempfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlparse, parse_qs, unquote

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8099
BASE = f"http://127.0.0.1:{PORT}"
PHOTO = os.path.join(tempfile.gettempdir(), "arara-mock-photo.jpg")
if not os.path.exists(PHOTO):
    subprocess.run(["convert", "-size", "400x400", "radial-gradient:#f6d365-#5e3a8c", "-fill", "#ffffff40",
                    "-draw", "circle 200,170 200,95", "-draw", "ellipse 200,400 140,130 180,360", PHOTO], check=False)

def phrase(q, field):
    m = re.search(field + r':"((?:[^"\\]|\\.)*)"', q)
    return re.sub(r"\\(.)", r"\1", m.group(1)) if m else ""

GENIUS_LRC = """[00:01.00]Acordei com o mar batendo na janela
[00:05.00]O sal no café, a rede ainda amarela
[00:09.00]Meu pai dizia que a maré não espera
[00:13.00]Quem fica olhando o barco virar quimera
[00:17.00]Maré alta, leva o que eu não disse
[00:21.00]Devolve na areia tudo o que eu fugisse
[00:25.00]Maré alta, me ensina a voltar
[00:29.00]Que a casa da gente é onde o vento quer ficar
[00:33.00]Vendi a jangada pra pagar a passagem
[00:37.00]São Paulo cinza, nenhuma paisagem
[00:41.00]Mas toda noite eu sonho com a vazante
[00:45.00]E acordo salgado, igual um navegante
[00:49.00]Maré alta, leva o que eu não disse
[00:53.00]Devolve na areia tudo o que eu fugisse
[00:57.00]Maré alta, me ensina a voltar
[01:01.00]Que a casa da gente é onde o vento quer ficar
"""
GENIUS_SONG = {"id": 4242, "title": "Maré Alta", "url": "https://genius.com/Banda-vento-sul-mare-alta-lyrics",
    "primary_artist": {"name": "Banda Vento Sul"}, "artist_names": "Banda Vento Sul",
    "description": {"plain": "“Maré Alta” abre o segundo disco da Banda Vento Sul (fictícia, só para testes). "
        "A letra conta a história de um filho de pescador que vende a jangada da família para tentar a vida em São Paulo "
        "e passa a sonhar todas as noites com o mar.\n\nSegundo o vocalista, a maré é uma metáfora para tudo o que a gente "
        "deixa para trás: ela leva embora, mas sempre devolve alguma coisa na areia."}}
GENIUS_NOTES = [
    ("Meu pai dizia que a maré não espera\nQuem fica olhando o barco virar quimera",
     "Ditado comum entre pescadores do litoral: quem demora a sair perde a maré boa. “Quimera” aqui é o sonho que nunca se realiza — "
     "o pai avisa que ficar só sonhando faz o barco (e a vida) passar.", True, 31),
    ("Maré alta, leva o que eu não disse\nDevolve na areia tudo o que eu fugisse",
     "O refrão pede que o mar leve as palavras não ditas ao pai e devolva, como o mar devolve objetos à praia, tudo aquilo de que o narrador fugiu. "
     "É o coração da música: partir não apaga o que ficou.", False, 18),
    ("Vendi a jangada pra pagar a passagem",
     "A jangada era o sustento da família. Vendê-la é cortar o último laço com a vida de pescador — "
     "uma imagem forte da migração do Nordeste para o Sudeste.", False, 12),
    ("E acordo salgado, igual um navegante",
     "“Salgado” tem duplo sentido: o gosto do mar que ele sente nos sonhos e as lágrimas de quem acorda longe de casa.", False, 7),
]

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, obj, ctype="application/json"):
        body = obj if isinstance(obj, bytes) else json.dumps(obj).encode()
        self.send_response(200); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

    def do_GET(self):
        if self.path.startswith("/ws/2/"):
            import time; sys.stderr.write(f"{time.time():.3f} {self.path[:90]}\n"); sys.stderr.flush()
        u = urlparse(self.path); q = parse_qs(u.query).get("query", [""])[0]; p = u.path
        # ---- Genius ----
        if p in ("/search", "/songs/4242", "/referents"):
            if self.headers.get("Authorization", "") in ("", "Bearer ", "Bearer errado"):
                self.send_response(401); self.end_headers(); return
            if p == "/search":
                text = parse_qs(u.query).get("q", [""])[0].lower()
                hits = [{"type": "song", "result": GENIUS_SONG}] if "maré alta" in text or "mare alta" in text else []
                if "drive slow" in text:
                    # a translation page first, like the real search often does
                    hits = [{"type": "song", "result": {"id": 1, "title": "Kanye West - Drive Slow (Traducción al Español)", "primary_artist": {"name": "Genius Traducciones al Español"}}},
                            {"type": "song", "result": dict(GENIUS_SONG, title="Drive Slow", primary_artist={"name": "Kanye West"}, artist_names="Kanye West (Ft. GLC & Paul Wall)")}]
                return self.send({"meta": {"status": 200}, "response": {"hits": hits}})
            if p == "/songs/4242":
                return self.send({"meta": {"status": 200}, "response": {"song": GENIUS_SONG}})
            page = int(parse_qs(u.query).get("page", ["1"])[0])
            refs = [] if page > 1 else [{"fragment": f, "classification": "accepted",
                "annotations": [{"body": {"plain": t}, "verified": v, "votes_total": n}]} for f, t, v, n in GENIUS_NOTES]
            return self.send({"meta": {"status": 200}, "response": {"referents": refs}})
        if p == "/ws/2/artist/" and "tag:" in q:
            # "Similares": artists filed under a tag (made-up names, one already in the test library).
            t = phrase(q, "tag"); area = phrase(q, "area")
            names = [("Os Coqueiros", "Group", "Brazil"), ("Banda Vento Sul", "Group", "Brazil"), ("Clara Duarte", "Person", "Brazil"),
                     ("Trio Areia Fina", "Group", "Brazil"), ("Rafa Monteiro", "Person", "Brazil"), ("Coletivo Farol", "Group", "Brazil")]
            if not area:
                names += [("The Paper Lanterns", "Group", "United Kingdom"), ("Mira Halvorsen", "Person", "Norway"), ("Static Orchard", "Group", "United States")]
            return self.send({"artists": [{"id": "tag-" + n.replace(" ", "_"), "name": n, "type": ty, "area": {"name": ar}, "score": 100} for n, ty, ar in names]})
        if p == "/ws/2/artist/":
            n = phrase(q, "artist"); return self.send({"artists": [{"id": "art-" + n.replace(" ", "_"), "name": n, "score": 100}]})
        if p.startswith("/ws/2/artist/"):
            n = unquote(p.split("/")[-1][4:]).replace("_", " ")
            group = "Banda" in n
            return self.send({"id": p.split("/")[-1], "name": n, "type": "Group" if group else "Person",
                "disambiguation": "", "area": {"name": "Brasil"}, "begin-area": {"name": "Recife" if group else "Salvador"},
                "life-span": {"begin": "2009-05-02" if group else "1991-08-14", "ended": False},
                "genres": ([{"name": "alternative rock", "count": 5}, {"name": "rock", "count": 4}, {"name": "brazilian", "count": 2}, {"name": "mpb", "count": 1}] if group else
                           [{"name": "mpb", "count": 5}, {"name": "pop brasileiro", "count": 3}, {"name": "folk", "count": 1}]),
                "relations": [{"type": "wikidata", "url": {"resource": "https://www.wikidata.org/wiki/Q42" + str(len(n))}}]})
        if p.startswith("/wiki/Special:EntityData/"):
            qid = p.split("/")[-1][:-5]
            return self.send({"entities": {qid: {"sitelinks": {"ptwiki": {"title": "Artista " + qid}}}}})
        if p.startswith("/api/rest_v1/page/summary/"):
            return self.send({"extract": "Personagem fictício usado nos testes do Arara Music. Começou tocando em bares e festivais independentes, "
                "lançou discos por um selo pequeno e ficou conhecido pelas letras sobre o litoral e a vida no interior. "
                "Os dados desta página vêm de um servidor de teste e não descrevem ninguém de verdade; com internet, "
                "o aplicativo mostra aqui o resumo da Wikipédia em português e, se não houver, em inglês.",
                "content_urls": {"desktop": {"page": "https://pt.wikipedia.org/wiki/Teste"}},
                "thumbnail": {"source": BASE + "/photo.jpg"}})
        if p == "/photo.jpg":
            return self.send(open(PHOTO, "rb").read(), "image/jpeg")
        if p == "/ws/2/release/":
            # Two editions, a later Japanese one with a bonus track listed first
            # (like real searches do): the original should be picked.
            t = phrase(q, "release"); a = phrase(q, "artist"); b = t.replace(" ", "_")
            credit = [{"name": a, "artist": {"name": a}}]
            return self.send({"releases": [
                {"id": "rel-JP-" + b, "title": t, "status": "Official", "score": 100, "date": "2022-06-01", "country": "JP",
                 "track-count": 11, "barcode": "4580000000001", "artist-credit": credit},
                {"id": "rel-BR-" + b, "title": t, "status": "Official", "score": 98, "date": "2021-03-12", "country": "BR",
                 "track-count": 10, "barcode": "7891234567895", "artist-credit": credit}]})
        if p.startswith("/ws/2/release/"):
            rid = p.split("/")[-1]; country = rid[4:6]; t = unquote(rid[7:]).replace("_", " ")
            jp = country == "JP"
            return self.send({"id": rid, "title": t, "date": "2022-06-01" if jp else "2021-03-12", "country": country,
                "barcode": "4580000000001" if jp else "7891234567895",
                "label-info": [{"catalog-number": "PDR-021", "label": {"name": "Selo Pindorama"}}],
                "release-group": {"id": "rg1", "primary-type": "Album", "secondary-types": [], "first-release-date": "2021-03-12", "genres": []},
                "genres": [{"name": "mpb", "count": 4}, {"name": "nova mpb", "count": 2}], "media": [{"format": "Digital Media"}],
                "relations": [{"type": "wikidata", "url": {"resource": "https://www.wikidata.org/wiki/Q900"}}]})
        if p == "/ws/2/recording/":
            t = phrase(q, "recording"); return self.send({"recordings": [{"id": "rec-" + t.replace(" ", "_"), "title": t, "score": 100, "length": 200000}]})
        if p.startswith("/ws/2/recording/"):
            t = unquote(p.split("/")[-1][4:]).replace("_", " ")
            return self.send({"id": p.split("/")[-1], "title": t, "first-release-date": "2021-03-12", "isrcs": ["BRXYZ2100001"],
                "artist-credit": [{"name": "Lia Moreno", "artist": {"id": "a1", "name": "Lia Moreno"}}],
                "genres": [{"name": "mpb", "count": 3}],
                "relations": [
                    {"target-type": "artist", "type": "vocal", "attributes": ["lead vocals"], "artist": {"id": "a1", "name": "Lia Moreno"}},
                    {"target-type": "artist", "type": "vocal", "attributes": ["background vocals"], "artist": {"id": "a3", "name": "Bia Fontes"}},
                    {"target-type": "artist", "type": "instrument", "attributes": ["acoustic guitar"], "artist": {"id": "a2", "name": "Davi Rocha"}},
                    {"target-type": "artist", "type": "instrument", "attributes": ["percussion"], "artist": {"id": "a4", "name": "Jonas Pereira"}},
                    {"target-type": "artist", "type": "mastering", "attributes": [], "artist": {"id": "a5", "name": "Nina Barros"}},
                    {"target-type": "recording", "type": "samples material", "direction": "forward",
                     "recording": {"title": "Ciranda Antiga", "artist-credit": [{"name": "Quarteto Mangue"}]}},
                    {"target-type": "work", "type": "performance", "work": {"relations": [
                        {"target-type": "artist", "type": "composer", "attributes": [], "artist": {"id": "a1", "name": "Lia Moreno"}},
                        {"target-type": "artist", "type": "lyricist", "attributes": [], "artist": {"id": "a6", "name": "Paulo Vieira"}}]}},
                ]})
        self.send_response(404); self.end_headers()

ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
