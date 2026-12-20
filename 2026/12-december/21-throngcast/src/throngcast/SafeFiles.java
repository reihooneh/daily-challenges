package throngcast;

import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.CodingErrorAction;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.LinkOption;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;

/** File access with the checks every input and output goes through: regular files only, size caps, strict UTF-8. */
final class SafeFiles {
    private SafeFiles() { }

    /** Reads a regular (non-symlink) file of at most {@code max} bytes as strict UTF-8. */
    static String readText(Path p, long max) throws IOException {
        if (!Files.isRegularFile(p, LinkOption.NOFOLLOW_LINKS))
            throw new IllegalArgumentException("not a regular file: " + Venue.shorten(p.getFileName() == null ? "" : p.getFileName().toString()));
        byte[] buf;
        try (InputStream in = Files.newInputStream(p, LinkOption.NOFOLLOW_LINKS)) {
            buf = in.readNBytes((int) Math.min(Integer.MAX_VALUE - 8, max + 1));
        }
        if (buf.length > max) throw new IllegalArgumentException("file is larger than " + max + " bytes");
        try {
            return StandardCharsets.UTF_8.newDecoder()
                    .onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT)
                    .decode(ByteBuffer.wrap(buf)).toString();
        } catch (CharacterCodingException e) {
            throw new IllegalArgumentException("file is not valid UTF-8");
        }
    }

    /** Writes text to a new or existing regular file; refuses symlinks, directories and devices. */
    static void writeText(Path p, String text) throws IOException {
        if (Files.exists(p, LinkOption.NOFOLLOW_LINKS) && !Files.isRegularFile(p, LinkOption.NOFOLLOW_LINKS))
            throw new IllegalArgumentException("refusing to overwrite something that is not a regular file");
        Files.writeString(p, text, StandardCharsets.UTF_8, StandardOpenOption.CREATE, StandardOpenOption.TRUNCATE_EXISTING,
                StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS);
    }
}
