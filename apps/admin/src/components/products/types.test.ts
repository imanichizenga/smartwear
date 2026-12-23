import { expect, it } from 'vitest';
import type { MediaOut } from '@/lib/types';
import { emptyProduct, emptyVariant, replaceProductMedia, toApi } from './types';

function asset(id: string, type: MediaOut['type'] = 'IMAGE') {
  return { id, type, status: 'READY', alt: null } as MediaOut;
}

function product() {
  return {
    ...emptyProduct(),
    media: ['cover', 'back'].map((mediaId, sortOrder) => ({
      mediaId, sortOrder, media: asset(mediaId), alt: 'Blue denim', role: 'gallery', optionValueId: 'blue',
    })),
    variants: [{ ...emptyVariant(), mediaIds: ['cover', 'back'] }],
  };
}

it('replaces in place, preserving product details and variant links without mutating history', () => {
  const before = product();
  const after = toApi(replaceProductMedia(before, 'cover', asset('front')));
  expect(after.media[0]).toEqual({ mediaId: 'front', alt: 'Blue denim', role: 'gallery', optionValueId: 'blue', sortOrder: 0 });
  expect(after.variants[0]?.mediaIds).toEqual(['front', 'back']);
  expect(before.variants[0]?.mediaIds).toEqual(['cover', 'back']);
});

it('rejects duplicates, incompatible files, missing slots and unprocessed replacements', () => {
  const form = product();
  expect(replaceProductMedia(form, 'cover', asset('back'))).toBe(form);
  expect(replaceProductMedia(form, 'cover', asset('note', 'AUDIO'))).toBe(form);
  expect(replaceProductMedia(form, 'gone', asset('new'))).toBe(form);
  expect(replaceProductMedia(form, 'cover', { ...asset('new'), status: 'PROCESSING' })).toBe(form);
});

it('updates roles when swapping between video and image', () => {
  const film = replaceProductMedia(product(), 'back', asset('clip', 'VIDEO'));
  expect(film.media[1]?.role).toBe('video');
  expect(replaceProductMedia(film, 'clip', asset('photo')).media[1]?.role).toBe('gallery');
});
