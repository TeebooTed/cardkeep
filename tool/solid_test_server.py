"""Helpers for testing CardKeep's Solid pod sync against a local Community Solid
Server (CSS 7). Two commands:

  python3 tool/solid_test_server.py setup BASE EMAIL PASSWORD POD
      Creates an account with a password login and a pod named POD. Prints the
      WebID. Safe to run again: an existing account is logged into instead.

  python3 tool/solid_test_server.py login AUTHORIZE_URL EMAIL PASSWORD
      Plays the person in the browser: opens the authorize URL CardKeep built,
      logs in, picks the WebID, gives consent and follows the redirects until the
      browser would land on CardKeep's loopback callback, which it then calls.

Standard library only, so it runs on a bare CI runner.
"""
import http.cookiejar
import json
import sys
import urllib.error
import urllib.parse
import urllib.request


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def opener(follow=True):
    jar = http.cookiejar.CookieJar()
    handlers = [urllib.request.HTTPCookieProcessor(jar)]
    if not follow:
        handlers.append(NoRedirect())
    return urllib.request.build_opener(*handlers), jar


def call(op, url, body=None, method=None, token=None):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=method or ('POST' if body is not None else 'GET'))
    req.add_header('Accept', 'application/json')
    if data is not None:
        req.add_header('Content-Type', 'application/json')
    if token:
        req.add_header('Authorization', f'CSS-Account-Token {token}')
    try:
        with op.open(req) as r:
            text = r.read().decode()
            return r.status, (json.loads(text) if text.strip().startswith('{') else {}), r.headers
    except urllib.error.HTTPError as e:
        text = e.read().decode()
        try:
            return e.code, json.loads(text), e.headers
        except ValueError:
            return e.code, {'text': text}, e.headers


def setup(base, email, password, pod):
    base = base.rstrip('/') + '/'
    op, _ = opener()
    _, idx, _ = call(op, base + '.account/')
    status, res, _ = call(op, idx['controls']['password']['login'], {'email': email, 'password': password})
    if status == 200:
        token = res['authorization']
    else:
        _, res, _ = call(op, idx['controls']['account']['create'], {})
        token = res['authorization']
        _, idx, _ = call(op, base + '.account/', token=token)
        status, res, _ = call(op, idx['controls']['password']['create'], {'email': email, 'password': password}, token=token)
        assert status == 200, res
    _, idx, _ = call(op, base + '.account/', token=token)
    _, pods, _ = call(op, idx['controls']['account']['pod'], token=token)
    if not pods.get('pods'):
        status, res, _ = call(op, idx['controls']['account']['pod'], {'name': pod}, token=token)
        assert status == 200, res
    _, webids, _ = call(op, idx['controls']['account']['webId'], token=token)
    print(next(iter(webids['webIdLinks'])))


def login(authorize_url, email, password):
    """Follows the OIDC interaction the way a browser would, by CSS's JSON API."""
    op, _ = opener(follow=False)

    def follow(url):
        # Follows redirects until a page (200) or CardKeep's loopback callback.
        for _ in range(20):
            if urllib.parse.urlparse(url).hostname in ('127.0.0.1', 'localhost') and '/callback' in url \
                    and urllib.parse.urlparse(url).port != urllib.parse.urlparse(authorize_url).port:
                return url
            try:
                with op.open(urllib.request.Request(url, headers={'Accept': 'text/html'})) as r:
                    return url
            except urllib.error.HTTPError as e:
                if e.code in (301, 302, 303, 307, 308):
                    url = urllib.parse.urljoin(url, e.headers['Location'])
                    continue
                raise
        raise RuntimeError('too many redirects')

    url = follow(authorize_url)
    base = '{0.scheme}://{0.netloc}/'.format(urllib.parse.urlparse(authorize_url))
    for _ in range(10):
        if '/callback' in url and urllib.parse.urlparse(url).netloc != urllib.parse.urlparse(base).netloc:
            break
        _, idx, _ = call(op, base + '.account/')
        controls = idx['controls']
        status, prompt, _ = call(op, controls['oidc']['prompt'])
        p = prompt.get('prompt')
        # CSS 7: "account" = log in to the account, "login" = pick the WebID to
        # sign in as, "consent" = allow the app.
        if p == 'account':
            status, res, _ = call(op, controls['password']['login'], {'email': email, 'password': password, 'remember': True})
            assert status == 200, res
            # A browser carries on with the sign-in where the server points.
            if res.get('location'):
                url = follow(res['location'])
            continue
        if p == 'login':
            _, ids, _ = call(op, controls['oidc']['webId'])
            status, res, _ = call(op, controls['oidc']['webId'], {'webId': ids['webIdLinks'][0] if 'webIdLinks' in ids else ids['webIds'][0], 'remember': True})
            assert status == 200, res
            url = follow(res['location'])
            continue
        if p == 'consent':
            status, res, _ = call(op, controls['oidc']['consent'], {'remember': True})
            assert status == 200, res
            url = follow(res['location'])
            continue
        raise RuntimeError(f'unexpected prompt: {prompt}')
    # The browser lands on CardKeep's loopback callback.
    with urllib.request.urlopen(url) as r:
        print(r.status, url.split('?')[0])


if __name__ == '__main__':
    cmd = sys.argv[1]
    if cmd == 'setup':
        setup(*sys.argv[2:6])
    elif cmd == 'login':
        login(*sys.argv[2:5])
    else:
        raise SystemExit(__doc__)
