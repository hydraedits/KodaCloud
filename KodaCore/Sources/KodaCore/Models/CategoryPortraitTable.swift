import Foundation

/// Where the portraits of `BrowseCategories.portraitArtist`'s artists are, and where the face is in
/// each: addresses only, never the pictures. Looked up from the phone, a first visit to Search took
/// some forty requests one after another before its categories had their pictures, and YouTube
/// refuses a burst of those. An address that stops answering is looked up by name instead
/// (`YouTubeMusic.categoryPortrait`), as an artist missing here is.
///
/// Read from YouTube Music's own suggestions, signed out [December 2026].
public enum CategoryPortraitTable {
    public struct Portrait: Sendable {
        public let artwork: Artwork
        /// The area to keep in sight, in parts of the picture from its top left; nil without a face.
        public let face: CGRect?

        init(_ address: String, face: CGRect?) {
            artwork = Artwork(url: URL(string: "https://" + address)!, width: 120, height: 120)
            self.face = face
        }
    }

    /// By artist.
    public static let portraits: [String: Portrait] = [
        "Adrianne Lenker": Portrait("lh3.googleusercontent.com/jt0J7eqwQuJTq0114-fVBfdvCDaqfBU3dP6Ib2PW3JRxlNNe21Aas9WxoPRCk-R5lW_XqyvNJcr2FQ=w120-h120-p-l90-rj", face: CGRect(x: 0.345, y: 0.115, width: 0.258, height: 0.514)),
        "Anamanaguchi": Portrait("lh3.googleusercontent.com/y8bqj0tSm37rj09APnaHdrn56akC6GccMLkmvrBHLq5r3pZT0Kc2rNX6meQSCNG5rnsZeYPXRlk02zk=w120-h120-p-l90-rj", face: CGRect(x: 0.274, y: 0.011, width: 0.547, height: 0.686)),
        "Anitta": Portrait("yt3.googleusercontent.com/4zSDSTUYxZNl9kL5qy64JyJ4MAsbNuFg46vMol4ncfOJ3i-Ods1B0I6gGc6IZMjeMcq3HPhMn4dEYyk=w120-h120-p-l90-rj", face: CGRect(x: 0.284, y: 0.000, width: 0.375, height: 0.828)),
        "Aphex Twin": Portrait("yt3.googleusercontent.com/tAUxtg31jon8v0FpumXcKUbbvRfpVHNczCnIVGzEuyA9qJLC8JjgU2fsE5X54J6slECNG5sfb0IBzOli=w120-h120-p-l90-rj", face: CGRect(x: 0.113, y: 0.000, width: 0.887, height: 0.900)),
        "Arijit Singh": Portrait("lh3.googleusercontent.com/W_yOqnKSDYyeVOY_AsXhuAtb6rW3vCL3GtJ9DA1GxWOrJfyeSOqzvTv_TkFHijdkVPXWutASBlRFPg=w120-h120-p-l90-rj", face: CGRect(x: 0.370, y: 0.177, width: 0.220, height: 0.196)),
        "B.B. King": Portrait("yt3.ggpht.com/ytc/AIdro_ljeHROYg95kUEwTDaAw-59544aNqhm5SgY6Ux_U03GMw=w120-h120-p-l90-rj", face: CGRect(x: 0.223, y: 0.119, width: 0.172, height: 0.230)),
        "Bad Bunny": Portrait("yt3.googleusercontent.com/ploU_4iWpDoJlX3FOlwwd_yQcex0I8A0_665lePXAEBbNp1zn5g42eNwg5Q7lvYc2mG2--UNIYcIhww=w120-h120-p-l90-rj", face: CGRect(x: 0.323, y: 0.103, width: 0.358, height: 0.849)),
        "Ben&Ben": Portrait("lh3.googleusercontent.com/H313pmZ08YoQZlsSHiNoTY-q3m9udidpbQbwUWN2aQWyyr-EuDgymd0h3rSHEqtszHRI7dnG9BKGu1cw=w120-h120-p-l90-rj", face: CGRect(x: 0.261, y: 0.285, width: 0.475, height: 0.122)),
        "Beyoncé": Portrait("lh3.googleusercontent.com/GAR8Y4xuTIBIrOr0GPSPdhPc-aRvUCOXwiC0O75cKSP7uRoHFvb20K2ZwpaZwxp2IcSoXGBiAgjit-BC=w120-h120-p-l90-rj", face: CGRect(x: 0.392, y: 0.137, width: 0.169, height: 0.402)),
        "Bob Marley": Portrait("lh3.googleusercontent.com/elnCxv2T_zU4Fd_5dVP4V1MXTBPoAUe6djVxWVkejpZdR3aY9kaqxfdAPwZ8Qb8tRebUuhETpWXDR5UK=w120-h120-p-l90-rj", face: CGRect(x: 0.096, y: 0.000, width: 0.822, height: 0.601)),
        "Bonobo": Portrait("lh3.googleusercontent.com/rclQ1pu-zcU3hKc-IWiDH902DtTZ3uGB9uCqjhkZnmeW_EJBw7RMnojOAHKc_IV3b3xMZaFHhusNZA=w120-h120-p-l90-rj", face: CGRect(x: 0.326, y: 0.194, width: 0.218, height: 0.388)),
        "Brian Eno": Portrait("lh3.googleusercontent.com/n2AqnFGOBqtvhLkAMXNew0Kb13GxXybGRwzxvcHCEaxWPWlYHkT1eF0JnMpEVszY1xr0O8Wphyg4GQ=w120-h120-p-l90-rj", face: CGRect(x: 0.202, y: 0.000, width: 0.594, height: 1.000)),
        "Burna Boy": Portrait("lh3.googleusercontent.com/_QE_u2AbzzmENeNq9ixrSpB_dZHCgX1sX9_4NAzGIWTR8Gd6jHpGcUZlmG4ZjA97F7pHrErkFOdNfw=w120-h120-p-l90-rj", face: CGRect(x: 0.417, y: 0.083, width: 0.114, height: 0.269)),
        "Charli xcx": Portrait("yt3.googleusercontent.com/GdxP7qY6ssKh4VrUG7AsKi2JOB-_DLCWBgTEMAUibL5Un_FASQ9d8k_1sYybv6ZUss3S-eyH3XFPMtw=w120-h120-p-l90-rj", face: CGRect(x: 0.211, y: 0.000, width: 0.640, height: 1.000)),
        "Clairo": Portrait("yt3.googleusercontent.com/i15uKXrw4UWWHt0VC_h-O6mTBMC5a7UHKkZVTv8aoLJs-ntGv5xHRa8N5addRJvgGq6bPGnLrmxvv4g=w120-h120-p-l90-rj", face: CGRect(x: 0.223, y: 0.027, width: 0.374, height: 0.749)),
        "David Bowie": Portrait("lh3.googleusercontent.com/fvmHTHkbSyl8UJWW_qPw0zwKIcMHu55MbiHKKasiYYMZyAcmEELperJb3yeCGLlnNLjZbZfHg9AtF9g=w120-h120-p-l90-rj", face: CGRect(x: 0.362, y: 0.064, width: 0.182, height: 0.177)),
        "Deftones": Portrait("lh3.googleusercontent.com/7eRx2PBSECk4sHidGdOV2QHLS6KYEM7o_xWqNhQ-ZbMzUovN0S6mkVVtMVEXlqctZ5q9fOwB7_2Itgg=w120-h120-p-l90-rj", face: CGRect(x: 0.089, y: 0.066, width: 0.832, height: 0.462)),
        "Disclosure": Portrait("lh3.googleusercontent.com/VUUDweg1ac_S6o448DOwXY9GU_JMIhsxQdzMzn1eCOrSmgV353vqpG-L1yoVw4o_RzADoTHBAp2vfA=w120-h120-p-l90-rj", face: CGRect(x: 0.309, y: 0.310, width: 0.346, height: 0.192)),
        "Dua Lipa": Portrait("lh3.googleusercontent.com/aFx8s1fTuelgxONGbezmTG0EKR8r82uB5H-Q6ZJtssyCWLJWF8GfZNr4tHo84sXdFCPBKrA4R6zXOss=w120-h120-p-l90-rj", face: nil),
        "Erykah Badu": Portrait("yt3.googleusercontent.com/4n2qILrKWleNbxqokEEMctzFl0FD3oPD8_-QNDggfAen7SidXwA8Zt-3Ntq02L8SPUkS78DG7h_wBjaT=w120-h120-p-l90-rj", face: CGRect(x: 0.185, y: 0.144, width: 0.427, height: 0.856)),
        "FINNEAS": Portrait("yt3.googleusercontent.com/XTVAE9UyG5gzVL9QKci1GCtlRjcYmoOTqfxXfCCI6AeGmKd--7L1_86kTz7KmjLj5lS3_ye3=w120-h120-l90-rj", face: CGRect(x: 0.215, y: 0.124, width: 0.484, height: 0.645)),
        "Fairuz": Portrait("yt3.googleusercontent.com/ZIONSAndglfiCvZdwa0CNCrUFWN6EUvhQxyY6MtqRzzuZQYeg27M80K0LAikAZkmWcTgbSXXkA=w120-h120-l90-rj", face: CGRect(x: 0.044, y: 0.000, width: 0.951, height: 1.000)),
        "Fleet Foxes": Portrait("lh3.googleusercontent.com/e0P0XWJl_fupzoOyGpa9wk9bK7vnNFmf6n6pw5_wjU5Q__WzrAHzl7SwBFeMVLVBFT-cizlZT-46DQc=w120-h120-p-l90-rj", face: nil),
        "Jack Johnson": Portrait("lh3.googleusercontent.com/5FncNhIoyvFXIZR9OexCds-o7dvanWiwak_aWjIro48mepQMkHgSmoLcdpuFlruyfSitnQL3MDcA44wy=w120-h120-p-l90-rj", face: CGRect(x: 0.432, y: 0.177, width: 0.112, height: 0.225)),
        "Jay Chou": Portrait("yt3.googleusercontent.com/5vqNE8l4iYKmNCHd_YIgknhMF-W4ROcG5H7ZbdfOudxTcNSIIJrf9WpctLh43GlzFLmmcpMUxRQ918Kv=w120-h120-p-l90-rj", face: CGRect(x: 0.348, y: 0.110, width: 0.270, height: 0.240)),
        "Joe Hisaishi": Portrait("lh3.googleusercontent.com/bl-is2DdxmxOqNRjO1-m8pMYyru8VVEWo_dsXg-n5HfA8pZj__ahIyh1i8rG2KAadcPEuYkkLhvbjg=w120-h120-p-l90-rj", face: CGRect(x: 0.307, y: 0.361, width: 0.210, height: 0.257)),
        "Kacey Musgraves": Portrait("lh3.googleusercontent.com/EVT9GyIuRZT8lY2LaZSZ29ZJ2BUMlBnNLtFOLcijFP4RMW0cgyaBbbq6hELkaWXdyrsa8Su_GV-oBA=w120-h120-p-l90-rj", face: CGRect(x: 0.432, y: 0.179, width: 0.056, height: 0.133)),
        "Kendrick Lamar": Portrait("yt3.googleusercontent.com/uB8Magh99SvDyT_mcDYeNYxlVZ_F9WN-cJtAFMHw_Q-_N_8y5-uZiay8-EZSKKloNoWxymBzVehSF4PN=w120-h120-p-l90-rj", face: CGRect(x: 0.591, y: 0.282, width: 0.044, height: 0.088)),
        "Kirk Franklin": Portrait("yt3.googleusercontent.com/7y0kXA4BREnCkOP_BzqSTj-fPP7-5wg6Z7k7EefQhixHIp-Vt8Ydkibq8v2pmp1d2QyxjyI-Z2x2ciQ=w120-h120-p-l90-rj", face: CGRect(x: 0.407, y: 0.223, width: 0.242, height: 0.242)),
        "Mariah Carey": Portrait("yt3.googleusercontent.com/oLO-10qqftUHpT1KIdVwdzVRv7R-hS4vPAMkdMDpHP8urg03th8Vz_YzU9479OPI9Bcf3F4r7qsAT-c=w120-h120-p-l90-rj", face: CGRect(x: 0.364, y: 0.006, width: 0.385, height: 0.912)),
        "Matisyahu": Portrait("yt3.googleusercontent.com/TQOudJWm7gxr5DkBC7-LXQwGb49bpIUJo1tpsvokWWn2F7tbNoMgMX76dvRjakxKgF0Y-8uwT6HW_WPj=w120-h120-p-l90-rj", face: CGRect(x: 0.263, y: 0.000, width: 0.329, height: 0.590)),
        "Miles Davis": Portrait("lh3.googleusercontent.com/RgU9lxCfVPGtTHV9ipuqFqk8BfW0F166wKLBkmdGKQX7M_a9ti7FsGGOyZA0lj3rvaOLxtBPRQYYUts=w120-h120-p-l90-rj", face: CGRect(x: 0.157, y: 0.109, width: 0.641, height: 0.571)),
        "Nirvana": Portrait("yt3.googleusercontent.com/yoFwkvvbmM3u7q0VM_HpjCnsaViQx3gWuycm5OsdmRqWBHL4LyIpNQ5kemdcoW7zrGETTutR_5c_xk8=w120-h120-p-l90-rj", face: CGRect(x: 0.189, y: 0.128, width: 0.523, height: 0.533)),
        "Nujabes": Portrait("lh3.googleusercontent.com/QXgAPLxZ7l1Iz_ANq6PnYytjed9UpcGGKFCAtgr_xtvhV1qslEa1EQHvxCSZySOGjtgEQuC9v-QP_AA_=w120-h120-p-l90-rj", face: nil),
        "Paramore": Portrait("yt3.googleusercontent.com/302b-QV3HY1-IE-qMD1tHKoHlA4GczxhZWUBuTdYSJzC8WQQdOB6lb9zfq1FLTZypjKGgnGAYg=w120-h120-l90-rj", face: nil),
        "Pharrell Williams": Portrait("lh3.googleusercontent.com/4tfdSY9xKgidwJ8GwVmiKAFMfSAW-5TEXCy78ATFMzXjg57kXNx_pmLCuJafVE8R3wGkhxquy0np5Ok=w120-h120-p-l90-rj", face: CGRect(x: 0.380, y: 0.000, width: 0.287, height: 0.649)),
        "Phoebe Bridgers": Portrait("yt3.googleusercontent.com/y5CeiDDqMV9ebeHcwjueId_x7YJnwd8UCt3wOvGTYtONo6TGuOE3MvDNY-eCYf1m8SlTtMr_n-mPM5s=w120-h120-p-l90-rj", face: nil),
        "Prince": Portrait("yt3.googleusercontent.com/VCwDeUl4U1UdEpXsYnkvYsqH9KVsWINZwSIgaipN7TEpiF4vwJ_QJ9khQUJlQ4qFETlgXZ0MMa1--Ek=w120-h120-p-l90-rj", face: CGRect(x: 0.463, y: 0.145, width: 0.118, height: 0.315)),
        "ROSALÍA": Portrait("lh3.googleusercontent.com/gYQfHNwupieC5fsiFqa9P4bjogcTgDg2ChBB_9CnsYbaGy0ZsXgZ8zBufXmcy1zjggMB8poaof2PMA=w120-h120-p-l90-rj", face: CGRect(x: 0.521, y: 0.126, width: 0.147, height: 0.349)),
        "Radiohead": Portrait("lh3.googleusercontent.com/G-Vsaq4pw6Bl5Ny4p_wV9obzu_eyZxynQycvCvQru4Wglzfxg4NO9owDKnSlKys_-WRzPEc0O6ydGA=w120-h120-p-l90-rj", face: nil),
        "SZA": Portrait("lh3.googleusercontent.com/c-ILO8kXxjY6HhqSkoClWPUtPfHYQW6iHr51EiQOaZiUZ7IZr_WwwkyqclAOFyZgLpC3R0dPXuZiRt0=w120-h120-p-l90-rj", face: CGRect(x: 0.399, y: 0.194, width: 0.290, height: 0.688)),
        "Sade": Portrait("lh3.googleusercontent.com/-6J6MJnSbb1VLEl5DOuJDc4t-LmtmBjRz05GCSUz0WccmuC56ubIJ7e1VCRrw5GlzlRveHDl6ozUWJe_=w120-h120-p-l90-rj", face: CGRect(x: 0.569, y: 0.297, width: 0.158, height: 0.374)),
        "The Prodigy": Portrait("lh3.googleusercontent.com/T6tDVkRwiyBctIvUpMYd8RWaH2V0BsNkqZnmrxxkY8An2t2_htNtHRZeYDJBopu-p3GC2wq1OvHB9F4=w120-h120-p-l90-rj", face: CGRect(x: 0.314, y: 0.263, width: 0.402, height: 0.179)),
        "The Weeknd": Portrait("lh3.googleusercontent.com/U-SAmNOu4TynE818gLCfKsuHZ0U5YNEtO9mrjSI9WCCKERs98LzrCal5kajBBTQNwdcisoB2Bn-pHp4=w120-h120-p-l90-rj", face: CGRect(x: 0.114, y: 0.000, width: 0.763, height: 1.000)),
        "Tinashe": Portrait("lh3.googleusercontent.com/oBIFMtZAz1Oq037dLG0vIbpU4boyJVfzU95CFHiWg5STQXKtjfyG2PxvhA17bTU_-DMVKaXhUJopUXQ=w120-h120-p-l90-rj", face: CGRect(x: 0.055, y: 0.000, width: 0.314, height: 0.673)),
        "Tycho": Portrait("lh3.googleusercontent.com/gb6HGbaXJVHmPqtQ3CtMiEvZAxzblmzgDclSEi97Wbzo0NtUjXpNBB-lT0QV6siQlQxpdq6uLECEXkH-=w120-h120-p-l90-rj", face: CGRect(x: 0.268, y: 0.257, width: 0.295, height: 0.590)),
        "YOASOBI": Portrait("yt3.googleusercontent.com/8BbiNyyI7TOxlf0x0R-4JZB8x7cw-ML-yOjF8QW8rHSrViZacf-AqD-eqg2ccvbYr5C9URAa_vTJI3k=w120-h120-p-l90-rj", face: CGRect(x: 0.218, y: 0.066, width: 0.582, height: 0.388)),
        "Yuja Wang": Portrait("lh3.googleusercontent.com/sW0SH5Ay06ELQ-4WkGLrgfPhZTJvco8ALikeULoizQZ2FaZ3JZ6f44STbXSB3LkhxzpN5IAFhtLmaSE=w120-h120-p-l90-rj", face: CGRect(x: 0.300, y: 0.023, width: 0.364, height: 0.970)),
        "aespa": Portrait("yt3.googleusercontent.com/IHaT5THWcHxoQqkNfOEbE6cViaMbfIqhGqbhJnzr0HKfJvzZTvn536qXrnP2m4xqN9_snQYbB5CvJBJP=w120-h120-p-l90-rj", face: CGRect(x: 0.269, y: 0.169, width: 0.449, height: 0.311)),
        "Ólafur Arnalds": Portrait("yt3.googleusercontent.com/VbXFgDccEVtZhln4SOwqNS7TKdTw_WWg1bmROr3y1SKMGq1f97519kPrklUMx4yXrUQpkmJlM0tkgg=w120-h120-p-l90-rj", face: CGRect(x: 0.472, y: 0.008, width: 0.259, height: 0.690)),
    ]

    private static let byPicture = Dictionary(portraits.values.map { (picture($0.artwork.url), $0) }, uniquingKeysWith: { first, _ in first })

    /// What is known of the picture at `url`, whatever size it asks for.
    public static func portrait(at url: URL) -> Portrait? { byPicture[picture(url)] }

    private static func picture(_ url: URL) -> Substring {
        let text = url.absoluteString[...]
        return text.lastIndex(of: "=").map { text[..<$0] } ?? text
    }
}
