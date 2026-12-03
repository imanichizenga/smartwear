import { ROJ_ASSETS, rojWeb } from '@smartwear/brand';

/**
 * Admin boot splash (same pattern as apps/web, shorter: capped at adminCapMs): the Room Of Jeans intro on black, in the server-rendered HTML so it is on the very first paint (no
 * JavaScript needed). Once per browser session, for any entry URL. Never covers client-side navigations: it only
 * exists in the first document, and React never re-renders it (unmanaged innerHTML).
 *
 * Leaves when the intro has played (ROJ_ASSETS.intro.playMs) AND the app has hydrated (`sw:hydrated`), capped at
 * capMs; a tap or any key skips it. Fades out over 300 ms, then is removed. Reduced motion: the static logo for
 * reducedMotionMs. `?nosplash=1`, a second load in the same session, and bots (checked on the server) skip it.
 * aria-hidden, fixed, `contain: strict`: no layout shift, the page renders underneath for crawlers and LCP.
 */
export function BootSplash({ introSrc, logoSrc, capMs = ROJ_ASSETS.intro.adminCapMs }: { introSrc?: string; logoSrc?: string; capMs?: number }) {
  const intro = introSrc ?? rojWeb.intro(384);
  const srcSet = introSrc ? undefined : `${rojWeb.intro(256)} 256w, ${rojWeb.intro(384)} 384w, ${rojWeb.intro(512)} 512w`;
  const logo = logoSrc ?? rojWeb.logo(512, 'webp');
  const cfg = JSON.stringify({ play: ROJ_ASSETS.intro.playMs, cap: capMs, reduced: ROJ_ASSETS.intro.reducedMotionMs, logo });
  const html =
    `<div id="sw-boot" aria-hidden="true">` +
    `<img src="${intro}"${srcSet ? ` srcset="${srcSet}" sizes="240px"` : ''} width="240" height="240" alt="" fetchpriority="high" decoding="sync" draggable="false">` +
    `</div>` +
    `<script>${script(cfg)}</script>`;
  return <div id="sw-boot-host" suppressHydrationWarning dangerouslySetInnerHTML={{ __html: html }} />;
}

/** Inline, runs during parsing (before first paint) so a skipped splash is never seen. */
function script(cfg: string) {
  return `(function(){var c=${cfg},d=document,el=d.getElementById('sw-boot');if(!el)return;var w=window,K='sw.boot',done=false;
function metas(v){var m=d.querySelectorAll('meta[name="theme-color"]');for(var i=0;i<m.length;i++){if(v){m[i].setAttribute('data-sw-prev',m[i].content);m[i].content=v}else if(m[i].hasAttribute('data-sw-prev')){m[i].content=m[i].getAttribute('data-sw-prev');m[i].removeAttribute('data-sw-prev')}}}
function gone(){if(el.parentNode)el.parentNode.removeChild(el);metas(null)}
function out(){if(done)return;done=true;w.removeEventListener('pointerdown',out,true);w.removeEventListener('keydown',out,true);el.setAttribute('data-out','');setTimeout(gone,320)}
var seen=false;try{seen=sessionStorage.getItem(K)==='1';sessionStorage.setItem(K,'1')}catch(e){}
if(seen||/[?&]nosplash=1(&|$)/.test(location.search)){gone();return}
metas('#000000');
var reduced=w.matchMedia&&w.matchMedia('(prefers-reduced-motion: reduce)').matches;
if(reduced){var img=el.querySelector('img');img.removeAttribute('srcset');img.src=c.logo}
var played=false,hydrated=!!w.__swHydrated,min=Math.min(reduced?c.reduced:c.play,c.cap);
function check(){if(played&&hydrated)out()}
setTimeout(function(){played=true;check()},min);
w.addEventListener('sw:hydrated',function(){hydrated=true;check()});
setTimeout(out,c.cap);
w.addEventListener('pointerdown',out,true);w.addEventListener('keydown',out,true);
})();`;
}
