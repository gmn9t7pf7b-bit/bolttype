using System.Net;
using System.Text;
using System.Text.Json.Nodes;
using BoltType.Core;
using Xunit;

namespace BoltType.Core.Tests;

public class FeedbackTests
{
    sealed class FakeHandler(HttpStatusCode code, string body) : HttpMessageHandler
    {
        public HttpRequestMessage? Last;
        public string? LastBody;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            Last = request;
            LastBody = request.Content == null ? null : await request.Content.ReadAsStringAsync(ct);
            return new HttpResponseMessage(code) { Content = new StringContent(body, Encoding.UTF8, "application/json") };
        }
    }

    [Theory]
    [InlineData("fehler", "Geht nicht", "", null)]
    [InlineData("wunsch", "Bitte Dark Mode", "a@b.de", null)]
    [InlineData("lob", "Toll", "", "Bitte eine Kategorie wählen.")]
    [InlineData(null, "Toll", "", "Bitte eine Kategorie wählen.")]
    [InlineData("fehler", "  x ", "", "Bitte ein paar Worte schreiben.")]
    [InlineData("fehler", "Geht nicht", "kein-mail", "Die E-Mail-Adresse sieht nicht gültig aus.")]
    public void Validate_checks_inputs(string? cat, string text, string mail, string? expected) =>
        Assert.Equal(expected, Feedback.Validate(cat, text, mail));

    [Fact]
    public void Json_has_only_expected_fields_and_truncates()
    {
        var o = JsonNode.Parse(Feedback.BuildJson("sicherheit", new string('x', 5000), null))!.AsObject();
        Assert.Equal("bolttype", o["app"]!.GetValue<string>());
        Assert.Equal(Feedback.MaxText, o["text"]!.GetValue<string>().Length);
        Assert.False(o.ContainsKey("kontakt"));
        Assert.Equal(new[] { "app", "kategorie", "text", "version", "system" }, o.Select(kv => kv.Key).ToArray());
    }

    [Fact]
    public async Task Send_posts_json_to_https_endpoint()
    {
        var h = new FakeHandler(HttpStatusCode.OK, "{\"ok\":true}");
        var err = await Feedback.SendAsync("fehler", "Kugel hängt", "a@b.de", new HttpClient(h));
        Assert.Null(err);
        Assert.Equal(HttpMethod.Post, h.Last!.Method);
        Assert.Equal("https", h.Last.RequestUri!.Scheme);
        Assert.Equal("application/json", h.Last.Content!.Headers.ContentType!.MediaType);
        Assert.Equal("a@b.de", JsonNode.Parse(h.LastBody!)!["kontakt"]!.GetValue<string>());
    }

    [Fact]
    public async Task Send_shows_server_message_on_error()
    {
        var h = new FakeHandler(HttpStatusCode.TooManyRequests, "{\"error\":\"Bitte später noch einmal.\"}");
        Assert.Equal("Bitte später noch einmal.", await Feedback.SendAsync("fehler", "Kugel hängt", null, new HttpClient(h)));
    }

    [Fact]
    public async Task Send_does_not_call_server_when_invalid()
    {
        var h = new FakeHandler(HttpStatusCode.OK, "{}");
        Assert.NotNull(await Feedback.SendAsync("fehler", "", null, new HttpClient(h)));
        Assert.Null(h.Last);
    }
}
