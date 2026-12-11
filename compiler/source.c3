module c3slc;
import std::collections::list, std::io::file;

typedef SourceId = uint;

faultdef SOURCE_NOT_FOUND;

<* Where the text of a source file came from: a file on disk, an input text in memory, or a library text in
   memory (architecture, section 9). *>
enum SourceOrigin {
    DISK,
    TEXT,
    LIBRARY,
}

struct SourceSpan {
    SourceId source;
    uint offset;
    uint length;
}

struct SourcePosition {
    uint line;
    uint column;
}

struct SourceFile {
    String path;
    String text;
    SourceOrigin origin;
    List{uint} line_starts;
}

struct SourceMap {
    Allocator allocator;
    List{SourceFile} files;
}

<* Create an empty source map.
   Destroy it with destroy_source_map.
   @param allocator : "Allocator for the paths, the texts, and the line tables." *>
fn SourceMap create_source_map(Allocator allocator) {
    SourceMap map = { .allocator = allocator };
    map.files.init(allocator);
    return map;
}

<* Free every file of the map.
   @param [&inout] map : "A map from create_source_map." *>
fn void destroy_source_map(SourceMap* map) {
    foreach (&file : map.files) {
        file.path.free(map.allocator);
        file.text.free(map.allocator);
        file.line_starts.free();
    }
    map.files.free();
}

<* Add a source text that is already in memory. The map keeps copies of the path and the text.
   @param [&inout] map : "The map that owns the new file."
   @param path : "The path that diagnostics show."
   @param text : "The source text."
   @param origin : "Where the text came from."
   @return "The id of the new file." *>
fn SourceId add_source(SourceMap* map, String path, String text, SourceOrigin origin = TEXT) {
    return adopt_source(map, path.copy(map.allocator), text.copy(map.allocator), origin);
}

<* Read a source file from disk.
   @param [&inout] map : "The map that owns the new file."
   @param path : "Path of the file."
   @return "The id of the new file, SOURCE_NOT_FOUND when the path names no file, or the fault of the read." *>
fn SourceId? load_source(SourceMap* map, String path) {
    if (!file::is_file(path)) return SOURCE_NOT_FOUND~;
    char[] text = file::load(map.allocator, path)!;
    return adopt_source(map, path.copy(map.allocator), (String)text, DISK);
}

<* The file with the id `id`. The pointer is valid until the next file is added.
   @param [&in] map : "The map that owns the file."
   @require (sz)id < map.files.len() : "id must name a file of the map" *>
fn SourceFile* source_file(SourceMap* map, SourceId id) {
    return map.files.get_ref((sz)id);
}

<* The 1-based line and column of a byte offset. A column counts bytes.
   @param [&in] map : "The map that owns the file."
   @require (sz)id < map.files.len() : "id must name a file of the map" *>
fn SourcePosition position_of(SourceMap* map, SourceId id, uint offset) {
    SourceFile* file = source_file(map, id);
    sz low = 0;
    sz high = file.line_starts.len();
    while (high - low > 1) {
        sz middle = (low + high) / 2;
        if (file.line_starts[middle] <= offset) {
            low = middle;
        } else {
            high = middle;
        }
    }
    return { .line = (uint)low + 1, .column = offset - file.line_starts[low] + 1 };
}

fn SourceId adopt_source(SourceMap* map, String path, String text, SourceOrigin origin) @private {
    SourceFile file = { .path = path, .text = text, .origin = origin };
    file.line_starts.init(map.allocator);
    file.line_starts.push(0);
    foreach (uint index, c : text) {
        if (c == '\n') file.line_starts.push(index + 1);
    }
    map.files.push(file);
    return (SourceId)(map.files.len() - 1);
}
