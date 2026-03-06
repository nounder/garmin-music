#include <libmtp.h>

#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

typedef struct _PTPParams PTPParams;

typedef struct _PTPObjectInfo {
  uint32_t StorageID;
  uint16_t ObjectFormat;
  uint16_t ProtectionStatus;
  uint64_t ObjectCompressedSize;
  uint16_t ThumbFormat;
  uint32_t ThumbCompressedSize;
  uint32_t ThumbPixWidth;
  uint32_t ThumbPixHeight;
  uint32_t ImagePixWidth;
  uint32_t ImagePixHeight;
  uint32_t ImageBitDepth;
  uint32_t ParentObject;
  uint16_t AssociationType;
  uint32_t AssociationDesc;
  uint32_t SequenceNumber;
  char *Filename;
  time_t CaptureDate;
  time_t ModificationDate;
  char *Keywords;
} PTPObjectInfo;

extern uint16_t ptp_sendobjectinfo(PTPParams *params,
                                   uint32_t *store,
                                   uint32_t *parenthandle,
                                   uint32_t *handle,
                                   PTPObjectInfo *objectinfo);
extern uint16_t ptp_sendobject(PTPParams *params, unsigned char *object, uint64_t size);
extern uint16_t ptp_mtp_setobjectreferences(PTPParams *params,
                                            uint32_t handle,
                                            uint32_t *ohArray,
                                            uint32_t arraylen);
extern const char *ptp_strerror(uint16_t ret, uint16_t vendor);

#define PTP_RC_OK 0x2001
#define PTP_OFC_MTP_AbstractAudioVideoPlaylist 0xba05
#define PTP_OFC_MTP_M3UPlaylist 0xba11

static void usage(void) {
  fprintf(stderr,
          "Usage:\n"
          "  m3uctl create [--root] <playlist-name> <file-id|filename> [more...]\n"
          "  m3uctl create-abstract <playlist-name> <file-id|filename> [more...]\n"
          "  m3uctl upload-text [--root] <playlist-name.m3u8> <file-id|filename> [more...]\n"
          "  m3uctl upload-playlist [--root] <playlist-name.m3u8> <file-id|filename> [more...]\n"
          "  m3uctl set-refs <playlist-id> <file-id|filename> [more...]\n");
}

static void dump_error_and_exit(LIBMTP_mtpdevice_t *device, int code) {
  if (device != NULL) {
    LIBMTP_Dump_Errorstack(device);
    LIBMTP_Clear_Errorstack(device);
  }
  exit(code);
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

static const char *basename_or_self(const char *value) {
  const char *slash = strrchr(value, '/');
  return slash == NULL ? value : slash + 1;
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

static uint32_t resolve_file_id(LIBMTP_mtpdevice_t *device, const char *value) {
  LIBMTP_file_t *files;
  LIBMTP_file_t *iter;
  const char *needle = basename_or_self(value);
  uint32_t id = 0;

  if (parse_u32(value, &id)) {
    return id;
  }

  files = LIBMTP_Get_Filelisting_With_Callback(device, NULL, NULL);
  iter = files;
  while (iter != NULL) {
    if (iter->filename != NULL && strcasecmp(iter->filename, needle) == 0) {
      id = iter->item_id;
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

  if (id == 0) {
    fprintf(stderr, "Could not resolve file on device: %s\n", value);
    exit(1);
  }

  return id;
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

static LIBMTP_file_t *must_get_file(LIBMTP_mtpdevice_t *device, uint32_t file_id) {
  LIBMTP_file_t *file = LIBMTP_Get_Filemetadata(device, file_id);
  if (file == NULL) {
    fprintf(stderr, "Could not read file metadata for %u\n", file_id);
    dump_error_and_exit(device, 1);
  }
  return file;
}

static char *build_playlist_name(const char *name) {
  size_t len = strlen(name);
  const char *suffix = ".m3u";
  char *result;

  if (len >= 4 && strcasecmp(name + len - 4, suffix) == 0) {
    return strdup(name);
  }

  result = malloc(len + 5);
  if (result == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  memcpy(result, name, len);
  memcpy(result + len, suffix, 5);
  return result;
}

static char *build_abstract_playlist_name(const char *name) {
  size_t len = strlen(name);
  const char *suffix = ".pla";
  char *result;

  if (len >= 4 && strcasecmp(name + len - 4, suffix) == 0) {
    return strdup(name);
  }

  result = malloc(len + 5);
  if (result == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  memcpy(result, name, len);
  memcpy(result + len, suffix, 5);
  return result;
}

static char *build_m3u_payload(LIBMTP_mtpdevice_t *device, const uint32_t *ids, uint32_t count, uint64_t *size_out) {
  uint32_t i;
  size_t capacity = 64;
  size_t length = 0;
  char *payload = malloc(capacity);

  if (payload == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  memcpy(payload, "#EXTM3U\n", 8);
  length = 8;

  for (i = 0; i < count; i++) {
    LIBMTP_file_t *file = must_get_file(device, ids[i]);
    const char *filename = file->filename != NULL ? file->filename : "";
    size_t filename_len = strlen(filename);
    size_t required = length + filename_len + 1;

    if (required + 1 > capacity) {
      while (required + 1 > capacity) {
        capacity *= 2;
      }
      payload = realloc(payload, capacity);
      if (payload == NULL) {
        fprintf(stderr, "Allocation failure\n");
        exit(1);
      }
    }

    memcpy(payload + length, filename, filename_len);
    length += filename_len;
    payload[length++] = '\n';
    payload[length] = '\0';

    LIBMTP_destroy_file_t(file);
  }

  *size_out = (uint64_t) length;
  return payload;
}

static void cmd_create(LIBMTP_mtpdevice_t *device, bool root_parent, const char *name, int argc, char **argv) {
  uint32_t count = 0;
  uint32_t *ids;
  uint32_t music_folder_id;
  LIBMTP_file_t *first_file;
  uint32_t storage_id;
  char *playlist_filename;
  char *payload;
  uint64_t payload_size;
  PTPObjectInfo objectinfo;
  uint32_t parent_id;
  uint32_t item_id = 0;
  uint16_t ret;

  if (argc < 1) {
    fprintf(stderr, "create requires at least one file id or filename\n");
    exit(1);
  }

  ids = resolve_file_ids(device, argc, argv, &count);
  music_folder_id = root_parent ? 0 : find_music_folder_id(device);

  first_file = must_get_file(device, ids[0]);
  storage_id = first_file->storage_id;
  LIBMTP_destroy_file_t(first_file);

  playlist_filename = build_playlist_name(name);
  payload = build_m3u_payload(device, ids, count, &payload_size);

  memset(&objectinfo, 0, sizeof(objectinfo));
  objectinfo.StorageID = storage_id;
  objectinfo.ObjectFormat = PTP_OFC_MTP_M3UPlaylist;
  objectinfo.ObjectCompressedSize = payload_size;
  objectinfo.ParentObject = music_folder_id;
  objectinfo.Filename = playlist_filename;

  parent_id = music_folder_id;
  ret = ptp_sendobjectinfo((PTPParams *) device->params, &storage_id, &parent_id, &item_id, &objectinfo);
  if (ret != PTP_RC_OK) {
    fprintf(stderr, "ptp_sendobjectinfo failed: 0x%04x (%s)\n", ret, ptp_strerror(ret, 0x00000006));
    free(payload);
    free(playlist_filename);
    free(ids);
    exit(1);
  }

  ret = ptp_sendobject((PTPParams *) device->params, (unsigned char *) payload, payload_size);
  if (ret != PTP_RC_OK) {
    fprintf(stderr, "ptp_sendobject failed: 0x%04x (%s)\n", ret, ptp_strerror(ret, 0x00000006));
    free(payload);
    free(playlist_filename);
    free(ids);
    exit(1);
  }

  ret = ptp_mtp_setobjectreferences((PTPParams *) device->params, item_id, ids, count);
  if (ret != PTP_RC_OK) {
    fprintf(stderr, "ptp_mtp_setobjectreferences failed: 0x%04x (%s)\n", ret, ptp_strerror(ret, 0x00000006));
    free(payload);
    free(playlist_filename);
    free(ids);
    exit(1);
  }

  printf("Created M3U playlist %u in %s: %s\n", item_id, root_parent ? "/" : "/Music", playlist_filename);

  free(payload);
  free(playlist_filename);
  free(ids);
}

static void cmd_create_abstract(LIBMTP_mtpdevice_t *device, const char *name, int argc, char **argv) {
  uint32_t count = 0;
  uint32_t *ids;
  LIBMTP_file_t *first_file;
  uint32_t storage_id;
  char *playlist_filename;
  unsigned char payload[1] = {0};
  PTPObjectInfo objectinfo;
  uint32_t parent_id = 0;
  uint32_t item_id = 0;
  uint16_t ret;

  if (argc < 1) {
    fprintf(stderr, "create-abstract requires at least one file id or filename\n");
    exit(1);
  }

  ids = resolve_file_ids(device, argc, argv, &count);
  first_file = must_get_file(device, ids[0]);
  storage_id = first_file->storage_id;
  LIBMTP_destroy_file_t(first_file);

  playlist_filename = build_abstract_playlist_name(name);

  memset(&objectinfo, 0, sizeof(objectinfo));
  objectinfo.StorageID = storage_id;
  objectinfo.ObjectFormat = PTP_OFC_MTP_AbstractAudioVideoPlaylist;
  objectinfo.ObjectCompressedSize = 1;
  objectinfo.ParentObject = 0;
  objectinfo.Filename = playlist_filename;

  ret = ptp_sendobjectinfo((PTPParams *) device->params, &storage_id, &parent_id, &item_id, &objectinfo);
  if (ret != PTP_RC_OK) {
    fprintf(stderr, "ptp_sendobjectinfo failed: 0x%04x (%s)\n", ret, ptp_strerror(ret, 0x00000006));
    free(playlist_filename);
    free(ids);
    exit(1);
  }

  ret = ptp_sendobject((PTPParams *) device->params, payload, sizeof(payload));
  if (ret != PTP_RC_OK) {
    fprintf(stderr, "ptp_sendobject failed: 0x%04x (%s)\n", ret, ptp_strerror(ret, 0x00000006));
    free(playlist_filename);
    free(ids);
    exit(1);
  }

  ret = ptp_mtp_setobjectreferences((PTPParams *) device->params, item_id, ids, count);
  if (ret != PTP_RC_OK) {
    fprintf(stderr, "ptp_mtp_setobjectreferences failed: 0x%04x (%s)\n", ret, ptp_strerror(ret, 0x00000006));
    free(playlist_filename);
    free(ids);
    exit(1);
  }

  printf("Created abstract playlist %u at /: %s\n", item_id, playlist_filename);
  free(playlist_filename);
  free(ids);
}

static void cmd_set_refs(LIBMTP_mtpdevice_t *device, const char *playlist_ref, int argc, char **argv) {
  uint32_t playlist_id;
  uint32_t count = 0;
  uint32_t *ids;
  uint16_t ret;

  if (!parse_u32(playlist_ref, &playlist_id)) {
    fprintf(stderr, "set-refs requires a numeric playlist ID\n");
    exit(1);
  }

  if (argc < 1) {
    fprintf(stderr, "set-refs requires at least one file id or filename\n");
    exit(1);
  }

  ids = resolve_file_ids(device, argc, argv, &count);
  ret = ptp_mtp_setobjectreferences((PTPParams *) device->params, playlist_id, ids, count);
  if (ret != PTP_RC_OK) {
    fprintf(stderr, "ptp_mtp_setobjectreferences failed: 0x%04x (%s)\n", ret, ptp_strerror(ret, 0x00000006));
    free(ids);
    exit(1);
  }

  printf("Updated playlist %u with %u references\n", playlist_id, count);
  free(ids);
}

static void cmd_upload_text(LIBMTP_mtpdevice_t *device, bool root_parent, const char *name, int argc, char **argv) {
  uint32_t count = 0;
  uint32_t *ids;
  uint32_t parent_id = root_parent ? 0 : find_music_folder_id(device);
  LIBMTP_file_t *filemeta;
  LIBMTP_file_t *genfile;
  char *playlist_filename;
  char *payload;
  uint64_t payload_size;
  char temp_template[] = "/tmp/garmin-playlist.XXXXXX";
  int fd;
  FILE *fp;
  int ret;

  if (argc < 1) {
    fprintf(stderr, "upload-text requires at least one file id or filename\n");
    exit(1);
  }

  ids = resolve_file_ids(device, argc, argv, &count);
  playlist_filename = strdup(name);
  if (playlist_filename == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  filemeta = must_get_file(device, ids[0]);
  payload = build_m3u_payload(device, ids, count, &payload_size);

  fd = mkstemp(temp_template);
  if (fd < 0) {
    perror("mkstemp");
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }

  fp = fdopen(fd, "wb");
  if (fp == NULL) {
    perror("fdopen");
    close(fd);
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }

  if (fwrite(payload, 1, (size_t) payload_size, fp) != payload_size) {
    perror("fwrite");
    fclose(fp);
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }
  fclose(fp);

  genfile = LIBMTP_new_file_t();
  if (genfile == NULL) {
    fprintf(stderr, "Could not allocate file metadata\n");
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }

  genfile->filesize = payload_size;
  genfile->filename = strdup(playlist_filename);
  genfile->filetype = LIBMTP_FILETYPE_TEXT;
  genfile->parent_id = parent_id;
  genfile->storage_id = filemeta->storage_id;

  ret = LIBMTP_Send_File_From_File(device, temp_template, genfile, NULL, NULL);
  if (ret != 0) {
    fprintf(stderr, "LIBMTP_Send_File_From_File failed for %s\n", playlist_filename);
    LIBMTP_destroy_file_t(genfile);
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    dump_error_and_exit(device, 1);
  }

  printf("Uploaded text playlist %u to %s: %s\n",
         genfile->item_id,
         root_parent ? "/" : "/Music",
         playlist_filename);

  LIBMTP_destroy_file_t(genfile);
  unlink(temp_template);
  free(payload);
  free(playlist_filename);
  free(ids);
  LIBMTP_destroy_file_t(filemeta);
}

static void cmd_upload_playlist(LIBMTP_mtpdevice_t *device, bool root_parent, const char *name, int argc, char **argv) {
  uint32_t count = 0;
  uint32_t *ids;
  uint32_t parent_id = root_parent ? 0 : find_music_folder_id(device);
  LIBMTP_file_t *filemeta;
  LIBMTP_file_t *genfile;
  char *playlist_filename;
  char *payload;
  uint64_t payload_size;
  char temp_template[] = "/tmp/garmin-playlist.XXXXXX";
  int fd;
  FILE *fp;
  int ret;

  if (argc < 1) {
    fprintf(stderr, "upload-playlist requires at least one file id or filename\n");
    exit(1);
  }

  ids = resolve_file_ids(device, argc, argv, &count);
  playlist_filename = strdup(name);
  if (playlist_filename == NULL) {
    fprintf(stderr, "Allocation failure\n");
    exit(1);
  }

  filemeta = must_get_file(device, ids[0]);
  payload = build_m3u_payload(device, ids, count, &payload_size);

  fd = mkstemp(temp_template);
  if (fd < 0) {
    perror("mkstemp");
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }

  fp = fdopen(fd, "wb");
  if (fp == NULL) {
    perror("fdopen");
    close(fd);
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }

  if (fwrite(payload, 1, (size_t) payload_size, fp) != payload_size) {
    perror("fwrite");
    fclose(fp);
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }
  fclose(fp);

  genfile = LIBMTP_new_file_t();
  if (genfile == NULL) {
    fprintf(stderr, "Could not allocate file metadata\n");
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    exit(1);
  }

  genfile->filesize = payload_size;
  genfile->filename = strdup(playlist_filename);
  genfile->filetype = LIBMTP_FILETYPE_PLAYLIST;
  genfile->parent_id = parent_id;
  genfile->storage_id = filemeta->storage_id;

  ret = LIBMTP_Send_File_From_File(device, temp_template, genfile, NULL, NULL);
  if (ret != 0) {
    fprintf(stderr, "LIBMTP_Send_File_From_File failed for playlist %s\n", playlist_filename);
    LIBMTP_destroy_file_t(genfile);
    unlink(temp_template);
    free(payload);
    free(playlist_filename);
    free(ids);
    LIBMTP_destroy_file_t(filemeta);
    dump_error_and_exit(device, 1);
  }

  printf("Uploaded playlist object %u to %s: %s\n",
         genfile->item_id,
         root_parent ? "/" : "/Music",
         playlist_filename);

  LIBMTP_destroy_file_t(genfile);
  unlink(temp_template);
  free(payload);
  free(playlist_filename);
  free(ids);
  LIBMTP_destroy_file_t(filemeta);
}

int main(int argc, char **argv) {
  LIBMTP_mtpdevice_t *device;
  bool root_parent = false;
  int argi = 1;

  if (argc < 2) {
    usage();
    return 1;
  }

  device = connect_device();

  if (strcmp(argv[1], "create") == 0) {
    argi++;
    if (argi < argc && strcmp(argv[argi], "--root") == 0) {
      root_parent = true;
      argi++;
    }

    if (argc - argi < 2) {
      usage();
      LIBMTP_Release_Device(device);
      return 1;
    }

    cmd_create(device, root_parent, argv[argi], argc - argi - 1, argv + argi + 1);
  } else if (strcmp(argv[1], "create-abstract") == 0) {
    if (argc < 4) {
      usage();
      LIBMTP_Release_Device(device);
      return 1;
    }
    cmd_create_abstract(device, argv[2], argc - 3, argv + 3);
  } else if (strcmp(argv[1], "upload-text") == 0) {
    argi++;
    if (argi < argc && strcmp(argv[argi], "--root") == 0) {
      root_parent = true;
      argi++;
    }
    if (argc - argi < 2) {
      usage();
      LIBMTP_Release_Device(device);
      return 1;
    }
    cmd_upload_text(device, root_parent, argv[argi], argc - argi - 1, argv + argi + 1);
  } else if (strcmp(argv[1], "upload-playlist") == 0) {
    argi++;
    if (argi < argc && strcmp(argv[argi], "--root") == 0) {
      root_parent = true;
      argi++;
    }
    if (argc - argi < 2) {
      usage();
      LIBMTP_Release_Device(device);
      return 1;
    }
    cmd_upload_playlist(device, root_parent, argv[argi], argc - argi - 1, argv + argi + 1);
  } else if (strcmp(argv[1], "set-refs") == 0) {
    if (argc < 4) {
      usage();
      LIBMTP_Release_Device(device);
      return 1;
    }
    cmd_set_refs(device, argv[2], argc - 3, argv + 3);
  } else {
    usage();
    LIBMTP_Release_Device(device);
    return 1;
  }

  LIBMTP_Release_Device(device);
  return 0;
}
