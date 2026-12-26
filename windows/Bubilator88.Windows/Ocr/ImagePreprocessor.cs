using System;

namespace Bubilator88.Windows.Ocr;

/// <summary>Turns the ink of a text line into the input of the recognizer.
/// Images are one byte per pixel.</summary>
internal static class ImagePreprocessor
{
    /// <summary>Height the recognition model was trained on.</summary>
    public const int ModelHeight = 48;
    public const int MarginX = 6;
    private const int MarginY = 3;

    /// <summary>
    /// Dark-on-light model input, <see cref="ModelHeight"/> pixels high: the line
    /// with a margin, doubled with Scale2x so that diagonal strokes stay smooth,
    /// then resized. The values are the three identical channels of the model.
    /// </summary>
    public static (float[] Values, int Width) ModelInput(byte[] ink, int width, int height)
    {
        int w = width + 2 * MarginX, h = height + 2 * MarginY;
        var padded = new byte[w * h];
        for (int y = 0; y < height; y++)
            ink.AsSpan(y * width, width).CopyTo(padded.AsSpan((y + MarginY) * w + MarginX));

        int modelWidth = Math.Max(16, (int)Math.Round(w * (double)ModelHeight / h));
        byte[] resized = Resize(Scale2x(padded, w, h), w * 2, h * 2, modelWidth, ModelHeight);
        var values = new float[3 * resized.Length];
        for (int i = 0; i < resized.Length; i++)
            values[i] = values[i + resized.Length] = values[i + 2 * resized.Length] = 1 - resized[i] / 127.5f;
        return (values, modelWidth);
    }

    /// <summary>EPX/Scale2x edge-aware 2x upscale.</summary>
    public static byte[] Scale2x(byte[] src, int width, int height)
    {
        var dst = new byte[width * height * 4];
        for (int y = 0; y < height; y++)
        {
            for (int x = 0; x < width; x++)
            {
                byte p = src[y * width + x];
                byte up = src[Math.Max(y - 1, 0) * width + x];
                byte down = src[Math.Min(y + 1, height - 1) * width + x];
                byte left = src[y * width + Math.Max(x - 1, 0)];
                byte right = src[y * width + Math.Min(x + 1, width - 1)];

                int o = y * 2 * width * 2 + x * 2;
                dst[o] = left == up && left != down && up != right ? up : p;
                dst[o + 1] = up == right && up != left && right != down ? right : p;
                dst[o + width * 2] = down == left && down != right && left != up ? left : p;
                dst[o + width * 2 + 1] = right == down && right != up && down != left ? down : p;
            }
        }
        return dst;
    }

    /// <summary>Bilinear resize.</summary>
    public static byte[] Resize(byte[] src, int width, int height, int newWidth, int newHeight)
    {
        var dst = new byte[newWidth * newHeight];
        for (int y = 0; y < newHeight; y++)
        {
            var (y0, y1, fy) = Sample(y, height, newHeight);
            for (int x = 0; x < newWidth; x++)
            {
                var (x0, x1, fx) = Sample(x, width, newWidth);
                double top = src[y0 * width + x0] * (1 - fx) + src[y0 * width + x1] * fx;
                double bottom = src[y1 * width + x0] * (1 - fx) + src[y1 * width + x1] * fx;
                dst[y * newWidth + x] = (byte)Math.Round(top * (1 - fy) + bottom * fy);
            }
        }
        return dst;

        static (int, int, double) Sample(int i, int size, int newSize)
        {
            double at = Math.Clamp((i + 0.5) * size / newSize - 0.5, 0, size - 1);
            int first = (int)at;
            return (first, Math.Min(first + 1, size - 1), at - first);
        }
    }
}
