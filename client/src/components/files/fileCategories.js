import { File, FileArchive, FileAudio, FileImage, FileText, FileVideo, Folder } from 'lucide-react';

/**
 * One table for how each category looks, used by file icons, filter chips and the
 * dashboard's usage bar, so "images are rose" everywhere.
 * Muted tints (UI refresh): the hues stay distinct for recognition but sit calmly next to
 * the gold palette; audio is orange so it doesn't read as the brand gold. Order = display order.
 * Categories come from the server (detected from file bytes), never from the name.
 */
export const CATEGORIES = {
  IMAGE: {
    label: 'Images',
    singular: 'Image',
    Icon: FileImage,
    tile: 'bg-rose-100/70 text-rose-700 dark:bg-rose-300/10 dark:text-rose-200/90',
    bar: 'bg-rose-400',
  },
  VIDEO: {
    label: 'Videos',
    singular: 'Video',
    Icon: FileVideo,
    tile: 'bg-violet-100/70 text-violet-700 dark:bg-violet-300/10 dark:text-violet-200/90',
    bar: 'bg-violet-400',
  },
  AUDIO: {
    label: 'Audio',
    singular: 'Audio',
    Icon: FileAudio,
    tile: 'bg-orange-100/70 text-orange-800 dark:bg-orange-300/10 dark:text-orange-200/90',
    bar: 'bg-orange-400',
  },
  DOCUMENT: {
    label: 'Documents',
    singular: 'Document',
    Icon: FileText,
    tile: 'bg-sky-100/70 text-sky-800 dark:bg-sky-300/10 dark:text-sky-200/90',
    bar: 'bg-sky-400',
  },
  ARCHIVE: {
    label: 'Archives',
    singular: 'Archive',
    Icon: FileArchive,
    tile: 'bg-emerald-100/70 text-emerald-800 dark:bg-emerald-300/10 dark:text-emerald-200/90',
    bar: 'bg-emerald-400',
  },
  OTHER: {
    label: 'Other',
    singular: 'File',
    Icon: File,
    tile: 'bg-stone-200/60 text-stone-700 dark:bg-stone-300/10 dark:text-stone-200/90',
    bar: 'bg-stone-400',
  },
};

export const FOLDER_LOOK = {
  label: 'Folder',
  Icon: Folder,
  tile: 'bg-brand-200/45 text-brand-600 dark:bg-brand-400/10 dark:text-brand-300',
};

export const categoryLook = (category) => CATEGORIES[category] ?? CATEGORIES.OTHER;
