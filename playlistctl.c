#include <libmtp.h>

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

static void usage(void) {
  fprintf(stderr,
          "Usage:\n"
          "  playlistctl list\n"
          "  playlistctl list-files\n"
          "  playlistctl show <playlist-id|playlist-name>\n"
          "  playlistctl create <playlist-name> <file-id|filename> [more...]\n"
          "  playlistctl replace <playlist-id|playlist-name> <file-id|filename> [more...]\n"
          "  playlistctl add <playlist-id|playlist-name> <file-id|filename> [more...]\n"
          "  playlistctl remove <playlist-id|playlist-name> <file-id|filename> [more...]\n"
          "  playlistctl rename <playlist-id|playlist-name> <new-name>\n"
          "  playlistctl delete <playlist-id|playlist-name>\n"
          "  playlistctl write-file <playlist-name> <file-id|filename> [more...]\n"
          "  playlistctl delete-file <playlist-file-id|playlist-filename>\n");
}

static void dump_error_and_exit(LIBMTP_mtpdevice_t *device, int code) {
  if (device != NULL) {
    LIBMTP_Dump_Errorstack(device);
    LIBMTP_Clear_Errorstack(device);
  }
  exit(code);
}

static const char *basename_or_self(const char *value) {
  const char *slash = strrchr(value, '/');
  return slash == NULL ? value : slash + 1;
}

static bool parse_u32(const char *value, uint32_t *out) {
  char *end = NULL;
  unsigned long parsed = strtoul(value, &end, 10);
  if (value[0] == '\0' || end == NULL || *end != '\0' || parsed == 0 || parsed > 0xffffffffUL) {
    return false;
  }
  *out = (uint32_t) parsed;
  return true;
}

static LIBMTP_mtpdevice_t *connect_device(void) {
  LIBMTP_mtpdevice_t *device;

  LIBMTP_Init();
  device = LIBMTP_Get_First_Device();
  if (device == NULL) {
    fprintf(stderr, "No Garmin/MTP device found. Connect the watch and try again.\n");
    exit(1);
  }

  return device;
}

static void print_track_ref(LIBMTP_mtpdevice_t *device, uint32_t id) {
  LIBMTP_track_t *track = LIBMTP_Get_Trackmetadata(device, id);
  if (track != NULL) {
    const char *artist = track->artist != NULL ? track->artist : "(unknown artist)";
    const char *title = track->title != NULL ? track->title : track->filename;
    printf("  %u %s - %s\n", id, artist, title != NULL ? title : "(unknown title)");
    LIBMTP_destroy_track_t(track);
    return;
  }
  LIBMTP_Clear_Errorstack(device);

  LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, id);
  if (file != NULL) {
    printf("  %u %s\n", id, file->filename != NULL ? file->filename : "(unknown file)");
    LIBMTP_destroy_file_t(file);
    return;
  }
  LIBMTP_Clear_Errorstack(device);

  printf("  %u INVALID\n", id);
}

static LIBMTP_playlist_t *find_playlist(LIBMTP_mtpdevice_t *device, const char *value) {
  uint32_t id;

  if (parse_u32(value, &id)) {
    return LIBMTP_Get_Playlist(device, id);
  }

  LIBMTP_playlist_t *all = LIBMTP_Get_Playlist_List(device);
  LIBMTP_playlist_t *iter = all;
  LIBMTP_playlist_t *match = NULL;

  while (iter != NULL) {
    if (iter->name != NULL && strcasecmp(iter->name, value) == 0) {
      match = LIBMTP_Get_Playlist(device, iter->playlist_id);
      break;
    }
    iter = iter->next;
  }

  while (all != NULL) {
    LIBMTP_playlist_t *next = all->next;
    all->next = NULL;
    LIBMTP_destroy_playlist_t(all);
    all = next;
  }

  return match;
}

static uint32_t resolve_file_id(LIBMTP_mtpdevice_t *device, const char *value) {
  uint32_t id;
  const char *needle = basename_or_self(value);

  if (parse_u32(value, &id)) {
    return id;
  }

  LIBMTP_file_t *files = LIBMTP_Get_Filelisting_With_Callback(device, NULL, NULL);
  LIBMTP_file_t *iter = files;
  uint32_t found = 0;

  while (iter != NULL) {
    if (iter->filename != NULL && strcasecmp(iter->filename, needle) == 0) {
      found = iter->item_id;
      break;
    }
    iter = iter->next;
  }

  while (files != NULL) {
    LIBMTP_file_t *next = files->next;
    files->next = NULL;
    LIBMTP_destroy_file_t(files);
    files = next;
  }

  if (found == 0) {
    fprintf(stderr, "Could not resolve file on device: %s\n", value);
    exit(1);
  }

  return found;
}

static uint32_t *resolve_file_ids(LIBMTP_mtpdevice_t *device, int argc, char **argv, uint32_t *count_out) {
  uint32_t *ids = calloc((size_t) argc, sizeof(uint32_t));
  int i;

  if (ids == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  for (i = 0; i < argc; i++) {
    ids[i] = resolve_file_id(device, argv[i]);
  }

  *count_out = (uint32_t) argc;
  return ids;
}

static uint32_t storage_id_for_file(LIBMTP_mtpdevice_t *device, uint32_t file_id) {
  LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, file_id);
  uint32_t storage_id;

  if (file == NULL) {
    fprintf(stderr, "Could not read file metadata for %u\n", file_id);
    dump_error_and_exit(device, 1);
  }

  storage_id = file->storage_id;
  LIBMTP_destroy_file_t(file);
  return storage_id;
}

static void destroy_file_list(LIBMTP_file_t *files) {
  while (files != NULL) {
    LIBMTP_file_t *next = files->next;
    files->next = NULL;
    LIBMTP_destroy_file_t(files);
    files = next;
  }
}

static uint32_t find_music_folder_id(LIBMTP_mtpdevice_t *device) {
  LIBMTP_folder_t *root = LIBMTP_Get_Folder_List(device);
  LIBMTP_folder_t *stack[256];
  size_t top = 0;
  uint32_t result = 0;

  if (root == NULL) {
    fprintf(stderr, "Could not enumerate device folders.\n");
    dump_error_and_exit(device, 1);
  }

  stack[top++] = root;
  while (top > 0) {
    LIBMTP_folder_t *folder = stack[--top];
    for (; folder != NULL; folder = folder->sibling) {
      if (folder->name != NULL && strcmp(folder->name, "Music") == 0) {
        result = folder->folder_id;
        break;
      }
      if (folder->child != NULL && top < (sizeof(stack) / sizeof(stack[0]))) {
        stack[top++] = folder->child;
      }
    }
    if (result != 0) {
      break;
    }
  }

  LIBMTP_destroy_folder_t(root);

  if (result == 0) {
    fprintf(stderr, "Could not find /Music on the device.\n");
    exit(1);
  }

  return result;
}

static int has_playlist_file_extension(const char *filename) {
  const char *dot;

  if (filename == NULL) {
    return 0;
  }

  dot = strrchr(filename, '.');
  if (dot == NULL) {
    return 0;
  }

  return strcasecmp(dot, ".m3u") == 0 || strcasecmp(dot, ".m3u8") == 0;
}

static char *normalize_playlist_filename(const char *value) {
  size_t len = strlen(value);
  const char *dot = strrchr(value, '.');
  char *result;

  if (dot != NULL && (strcasecmp(dot, ".m3u") == 0 || strcasecmp(dot, ".m3u8") == 0)) {
    size_t base_len = (size_t) (dot - value);
    const char *suffix = strcasecmp(dot, ".m3u") == 0 ? ".M3U" : ".M3U8";
    size_t suffix_len = strlen(suffix);

    result = malloc(base_len + suffix_len + 1);
    if (result == NULL) {
      fprintf(stderr, "Allocation failure\n");
      exit(1);
    }

    memcpy(result, value, base_len);
    memcpy(result + base_len, suffix, suffix_len + 1);
    return result;
  }

  result = malloc(len + 6);
  if (result == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  memcpy(result, value, len);
  memcpy(result + len, ".M3U8", 6);
  return result;
}

static char *build_playlist_file_payload(LIBMTP_mtpdevice_t *device,
                                         const uint32_t *ids,
                                         uint32_t count,
                                         uint64_t *size_out) {
  uint32_t i;
  size_t capacity = 64;
  size_t length = 0;
  char *payload = malloc(capacity);

  if (payload == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  payload[0] = '\0';

  for (i = 0; i < count; i++) {
    LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, ids[i]);
    const char *filename;
    size_t filename_len;
    size_t required;

    if (file == NULL) {
      fprintf(stderr, "Could not read file metadata for %u\n", ids[i]);
      free(payload);
      dump_error_and_exit(device, 1);
    }

    filename = file->filename != NULL ? file->filename : "";
    filename_len = strlen(filename);
    required = length + filename_len + (i + 1 < count ? 2 : 0);

    if (required + 1 > capacity) {
      while (required + 1 > capacity) {
        capacity *= 2;
      }
      payload = realloc(payload, capacity);
      if (payload == NULL) {
        LIBMTP_destroy_file_t(file);
        fprintf(stderr, "Allocation failure\n");
        exit(1);
      }
    }

    memcpy(payload + length, filename, filename_len);
    length += filename_len;
    if (i + 1 < count) {
      payload[length++] = '\r';
      payload[length++] = '\n';
    }
    payload[length] = '\0';

    LIBMTP_destroy_file_t(file);
  }

  *size_out = (uint64_t) length;
  return payload;
}

static LIBMTP_file_t *find_playlist_file(LIBMTP_mtpdevice_t *device, const char *value) {
  LIBMTP_file_t *files;
  LIBMTP_file_t *iter;
  LIBMTP_file_t *match = NULL;
  uint32_t music_folder_id = find_music_folder_id(device);
  uint32_t wanted_id;
  char *normalized = NULL;

  if (parse_u32(value, &wanted_id)) {
    LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, wanted_id);
    if (file != NULL && file->parent_id == music_folder_id && has_playlist_file_extension(file->filename)) {
      return file;
    }
    if (file != NULL) {
      LIBMTP_destroy_file_t(file);
    }
    LIBMTP_Clear_Errorstack(device);
    return NULL;
  }

  normalized = normalize_playlist_filename(value);
  files = LIBMTP_Get_Filelisting_With_Callback(device, NULL, NULL);
  iter = files;

  while (iter != NULL) {
    if (iter->parent_id == music_folder_id &&
        iter->filename != NULL &&
        has_playlist_file_extension(iter->filename) &&
        (strcasecmp(iter->filename, value) == 0 || strcasecmp(iter->filename, normalized) == 0)) {
      match = LIBMTP_Get_Filemetadata(device, iter->item_id);
      break;
    }
    iter = iter->next;
  }

  destroy_file_list(files);
  free(normalized);
  return match;
}

static void print_playlist(LIBMTP_mtpdevice_t *device, LIBMTP_playlist_t *playlist) {
  uint32_t i;

  printf("Playlist ID: %u\n", playlist->playlist_id);
  printf("Name: %s\n", playlist->name != NULL ? playlist->name : "(unnamed)");
  printf("Tracks: %u\n", playlist->no_tracks);
  for (i = 0; i < playlist->no_tracks; i++) {
    print_track_ref(device, playlist->tracks[i]);
  }
}

static int contains_id(const uint32_t *ids, uint32_t count, uint32_t wanted) {
  uint32_t i;
  for (i = 0; i < count; i++) {
    if (ids[i] == wanted) {
      return 1;
    }
  }
  return 0;
}

static void cmd_list(LIBMTP_mtpdevice_t *device) {
  LIBMTP_playlist_t *all = LIBMTP_Get_Playlist_List(device);

  if (all == NULL) {
    printf("No playlists.\n");
    return;
  }

  while (all != NULL) {
    LIBMTP_playlist_t *next = all->next;
    printf("%u %s (%u tracks)\n",
           all->playlist_id,
           all->name != NULL ? all->name : "(unnamed)",
           all->no_tracks);
    all->next = NULL;
    LIBMTP_destroy_playlist_t(all);
    all = next;
  }
}

static void cmd_list_files(LIBMTP_mtpdevice_t *device) {
  LIBMTP_file_t *files = LIBMTP_Get_Filelisting_With_Callback(device, NULL, NULL);
  LIBMTP_file_t *iter = files;
  uint32_t music_folder_id = find_music_folder_id(device);
  int found = 0;

  while (iter != NULL) {
    if (iter->parent_id == music_folder_id && has_playlist_file_extension(iter->filename)) {
      printf("%u %s (%llu bytes)\n",
             iter->item_id,
             iter->filename != NULL ? iter->filename : "(unnamed)",
             (unsigned long long) iter->filesize);
      found = 1;
    }
    iter = iter->next;
  }

  if (!found) {
    printf("No playlist files in /Music.\n");
  }

  destroy_file_list(files);
}

static void cmd_show(LIBMTP_mtpdevice_t *device, const char *playlist_ref) {
  LIBMTP_playlist_t *playlist = find_playlist(device, playlist_ref);
  if (playlist == NULL) {
    fprintf(stderr, "Playlist not found: %s\n", playlist_ref);
    exit(1);
  }

  print_playlist(device, playlist);
  LIBMTP_destroy_playlist_t(playlist);
}

static void cmd_create(LIBMTP_mtpdevice_t *device, const char *name, int argc, char **argv) {
  LIBMTP_playlist_t *playlist;
  uint32_t count = 0;

  if (argc < 1) {
    fprintf(stderr, "create requires at least one file id or filename\n");
    exit(1);
  }

  playlist = LIBMTP_new_playlist_t();
  if (playlist == NULL) {
    fprintf(stderr, "Could not allocate playlist structure\n");
    exit(1);
  }

  playlist->name = strdup(name);
  playlist->tracks = resolve_file_ids(device, argc, argv, &count);
  playlist->no_tracks = count;
  playlist->parent_id = 0;
  playlist->storage_id = storage_id_for_file(device, playlist->tracks[0]);

  if (LIBMTP_Create_New_Playlist(device, playlist) != 0) {
    fprintf(stderr,
            "Could not create playlist: %s\n"
            "This Garmin rejected playlist creation over raw MTP.\n"
            "Use Garmin Express for the supported playlist sync path.\n",
            name);
    LIBMTP_destroy_playlist_t(playlist);
    dump_error_and_exit(device, 1);
  }

  printf("Created playlist %u: %s\n", playlist->playlist_id, name);
  LIBMTP_destroy_playlist_t(playlist);
}

static void cmd_replace(LIBMTP_mtpdevice_t *device, const char *playlist_ref, int argc, char **argv) {
  LIBMTP_playlist_t *playlist = find_playlist(device, playlist_ref);
  uint32_t count = 0;

  if (playlist == NULL) {
    fprintf(stderr, "Playlist not found: %s\n", playlist_ref);
    exit(1);
  }

  free(playlist->tracks);
  playlist->tracks = resolve_file_ids(device, argc, argv, &count);
  playlist->no_tracks = count;

  if (LIBMTP_Update_Playlist(device, playlist) != 0) {
    fprintf(stderr,
            "Could not replace playlist contents: %s\n"
            "This Garmin rejected playlist updates over raw MTP.\n",
            playlist_ref);
    LIBMTP_destroy_playlist_t(playlist);
    dump_error_and_exit(device, 1);
  }

  printf("Updated playlist %u\n", playlist->playlist_id);
  LIBMTP_destroy_playlist_t(playlist);
}

static void cmd_add(LIBMTP_mtpdevice_t *device, const char *playlist_ref, int argc, char **argv) {
  LIBMTP_playlist_t *playlist = find_playlist(device, playlist_ref);
  uint32_t *new_ids;
  uint32_t extra_count = 0;
  uint32_t write_index;
  uint32_t i;

  if (playlist == NULL) {
    fprintf(stderr, "Playlist not found: %s\n", playlist_ref);
    exit(1);
  }

  new_ids = resolve_file_ids(device, argc, argv, &extra_count);
  playlist->tracks = realloc(playlist->tracks, sizeof(uint32_t) * (playlist->no_tracks + extra_count));
  if (playlist->tracks == NULL) {
    free(new_ids);
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  write_index = playlist->no_tracks;
  for (i = 0; i < extra_count; i++) {
    if (!contains_id(playlist->tracks, write_index, new_ids[i])) {
      playlist->tracks[write_index++] = new_ids[i];
    }
  }
  playlist->no_tracks = write_index;
  free(new_ids);

  if (LIBMTP_Update_Playlist(device, playlist) != 0) {
    fprintf(stderr,
            "Could not add tracks to playlist: %s\n"
            "This Garmin rejected playlist updates over raw MTP.\n",
            playlist_ref);
    LIBMTP_destroy_playlist_t(playlist);
    dump_error_and_exit(device, 1);
  }

  printf("Updated playlist %u\n", playlist->playlist_id);
  LIBMTP_destroy_playlist_t(playlist);
}

static void cmd_remove(LIBMTP_mtpdevice_t *device, const char *playlist_ref, int argc, char **argv) {
  LIBMTP_playlist_t *playlist = find_playlist(device, playlist_ref);
  uint32_t *remove_ids;
  uint32_t remove_count = 0;
  uint32_t write_index = 0;
  uint32_t i;

  if (playlist == NULL) {
    fprintf(stderr, "Playlist not found: %s\n", playlist_ref);
    exit(1);
  }

  remove_ids = resolve_file_ids(device, argc, argv, &remove_count);
  for (i = 0; i < playlist->no_tracks; i++) {
    if (!contains_id(remove_ids, remove_count, playlist->tracks[i])) {
      playlist->tracks[write_index++] = playlist->tracks[i];
    }
  }
  playlist->no_tracks = write_index;
  free(remove_ids);

  if (LIBMTP_Update_Playlist(device, playlist) != 0) {
    fprintf(stderr,
            "Could not remove tracks from playlist: %s\n"
            "This Garmin rejected playlist updates over raw MTP.\n",
            playlist_ref);
    LIBMTP_destroy_playlist_t(playlist);
    dump_error_and_exit(device, 1);
  }

  printf("Updated playlist %u\n", playlist->playlist_id);
  LIBMTP_destroy_playlist_t(playlist);
}

static void cmd_rename(LIBMTP_mtpdevice_t *device, const char *playlist_ref, const char *new_name) {
  LIBMTP_playlist_t *playlist = find_playlist(device, playlist_ref);
  if (playlist == NULL) {
    fprintf(stderr, "Playlist not found: %s\n", playlist_ref);
    exit(1);
  }

  if (LIBMTP_Set_Playlist_Name(device, playlist, new_name) != 0) {
    fprintf(stderr, "Could not rename playlist: %s\n", playlist_ref);
    LIBMTP_destroy_playlist_t(playlist);
    dump_error_and_exit(device, 1);
  }

  printf("Renamed playlist %u to %s\n", playlist->playlist_id, new_name);
  LIBMTP_destroy_playlist_t(playlist);
}

static void cmd_delete(LIBMTP_mtpdevice_t *device, const char *playlist_ref) {
  LIBMTP_playlist_t *playlist = find_playlist(device, playlist_ref);
  if (playlist == NULL) {
    fprintf(stderr, "Playlist not found: %s\n", playlist_ref);
    exit(1);
  }

  if (LIBMTP_Delete_Object(device, playlist->playlist_id) != 0) {
    fprintf(stderr, "Could not delete playlist: %s\n", playlist_ref);
    LIBMTP_destroy_playlist_t(playlist);
    dump_error_and_exit(device, 1);
  }

  printf("Deleted playlist %u\n", playlist->playlist_id);
  LIBMTP_destroy_playlist_t(playlist);
}

static void cmd_write_file(LIBMTP_mtpdevice_t *device, const char *playlist_name, int argc, char **argv) {
  uint32_t count = 0;
  uint32_t *ids;
  uint32_t music_folder_id;
  uint32_t storage_id;
  char *filename;
  char *payload;
  uint64_t payload_size;
  char temp_template[] = "/tmp/garmin-playlist-file.XXXXXX";
  int fd;
  FILE *fp;
  LIBMTP_file_t *existing;
  LIBMTP_file_t *genfile;

  if (argc < 1) {
    fprintf(stderr, "write-file requires at least one file id or filename\n");
    exit(1);
  }

  ids = resolve_file_ids(device, argc, argv, &count);
  music_folder_id = find_music_folder_id(device);
  storage_id = storage_id_for_file(device, ids[0]);
  filename = normalize_playlist_filename(playlist_name);
  payload = build_playlist_file_payload(device, ids, count, &payload_size);

  existing = find_playlist_file(device, filename);
  if (existing != NULL) {
    if (LIBMTP_Delete_Object(device, existing->item_id) != 0) {
      fprintf(stderr, "Could not replace existing playlist file: %s\n", filename);
      LIBMTP_destroy_file_t(existing);
      free(payload);
      free(filename);
      free(ids);
      dump_error_and_exit(device, 1);
    }
    LIBMTP_destroy_file_t(existing);
  }

  fd = mkstemp(temp_template);
  if (fd < 0) {
    perror("mkstemp");
    free(payload);
    free(filename);
    free(ids);
    exit(1);
  }

  fp = fdopen(fd, "wb");
  if (fp == NULL) {
    perror("fdopen");
    close(fd);
    unlink(temp_template);
    free(payload);
    free(filename);
    free(ids);
    exit(1);
  }

  if (payload_size > 0 && fwrite(payload, 1, (size_t) payload_size, fp) != payload_size) {
    perror("fwrite");
    fclose(fp);
    unlink(temp_template);
    free(payload);
    free(filename);
    free(ids);
    exit(1);
  }
  fclose(fp);

  genfile = LIBMTP_new_file_t();
  if (genfile == NULL) {
    fprintf(stderr, "Could not allocate file metadata\n");
    unlink(temp_template);
    free(payload);
    free(filename);
    free(ids);
    exit(1);
  }

  genfile->filesize = payload_size;
  genfile->filename = strdup(filename);
  genfile->filetype = LIBMTP_FILETYPE_UNKNOWN;
  genfile->parent_id = music_folder_id;
  genfile->storage_id = storage_id;

  if (LIBMTP_Send_File_From_File(device, temp_template, genfile, NULL, NULL) != 0) {
    fprintf(stderr, "Could not upload playlist file: %s\n", filename);
    LIBMTP_destroy_file_t(genfile);
    unlink(temp_template);
    free(payload);
    free(filename);
    free(ids);
    dump_error_and_exit(device, 1);
  }

  printf("Uploaded playlist file %u to /Music: %s\n", genfile->item_id, filename);

  LIBMTP_destroy_file_t(genfile);
  unlink(temp_template);
  free(payload);
  free(filename);
  free(ids);
}

static void cmd_delete_file(LIBMTP_mtpdevice_t *device, const char *playlist_ref) {
  LIBMTP_file_t *file = find_playlist_file(device, playlist_ref);

  if (file == NULL) {
    fprintf(stderr, "Playlist file not found: %s\n", playlist_ref);
    exit(1);
  }

  if (LIBMTP_Delete_Object(device, file->item_id) != 0) {
    fprintf(stderr, "Could not delete playlist file: %s\n", playlist_ref);
    LIBMTP_destroy_file_t(file);
    dump_error_and_exit(device, 1);
  }

  printf("Deleted playlist file %u: %s\n",
         file->item_id,
         file->filename != NULL ? file->filename : "(unnamed)");
  LIBMTP_destroy_file_t(file);
}

int main(int argc, char **argv) {
  LIBMTP_mtpdevice_t *device;

  if (argc < 2) {
    usage();
    return 1;
  }

  device = connect_device();

  if (strcmp(argv[1], "list") == 0) {
    cmd_list(device);
  } else if (strcmp(argv[1], "list-files") == 0) {
    cmd_list_files(device);
  } else if (strcmp(argv[1], "show") == 0 && argc == 3) {
    cmd_show(device, argv[2]);
  } else if (strcmp(argv[1], "create") == 0 && argc >= 4) {
    cmd_create(device, argv[2], argc - 3, argv + 3);
  } else if (strcmp(argv[1], "replace") == 0 && argc >= 4) {
    cmd_replace(device, argv[2], argc - 3, argv + 3);
  } else if (strcmp(argv[1], "add") == 0 && argc >= 4) {
    cmd_add(device, argv[2], argc - 3, argv + 3);
  } else if (strcmp(argv[1], "remove") == 0 && argc >= 4) {
    cmd_remove(device, argv[2], argc - 3, argv + 3);
  } else if (strcmp(argv[1], "rename") == 0 && argc == 4) {
    cmd_rename(device, argv[2], argv[3]);
  } else if (strcmp(argv[1], "delete") == 0 && argc == 3) {
    cmd_delete(device, argv[2]);
  } else if (strcmp(argv[1], "write-file") == 0 && argc >= 4) {
    cmd_write_file(device, argv[2], argc - 3, argv + 3);
  } else if (strcmp(argv[1], "delete-file") == 0 && argc == 3) {
    cmd_delete_file(device, argv[2]);
  } else {
    usage();
    LIBMTP_Release_Device(device);
    return 1;
  }

  LIBMTP_Release_Device(device);
  return 0;
}
