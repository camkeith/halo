# CommonMark sample

This file exercises every CommonMark block and inline kind, plus the GFM
extensions Halo reads. It is a test fixture for the Halo Markdown profile.

## ATX headings

# Heading level 1
## Heading level 2
### Heading level 3
#### Heading level 4
##### Heading level 5
###### Heading level 6

## Closed ATX heading ##

####### Seven hashes is a paragraph, not a heading.

#5 is not a heading either, because there is no space.

## Setext headings

Setext heading level 1
======================

Setext heading level 2
----------------------

A setext heading
over two lines
---

## Paragraphs and line breaks

A paragraph with a soft
line break inside it, and a second sentence.

A hard line break with two trailing spaces  
and one with a backslash\
at the end of the line.

Paragraph after a blank line. Leading spaces are dropped:

   Indented by three spaces is still a paragraph.

## Thematic breaks

***

---

___

- - -

 * * *

## Block quotes

> A block quote with one paragraph.

> A block quote with two lines
> and a second line.
>
> And a second paragraph.

> Lazy continuation
starts on the next line without a marker.

> Outer quote
>
> > Nested quote
> > continues here.

> # Heading in a quote
>
> - list in a quote
> - second item

## Bullet lists

- First item with a hyphen
- Second item
- Third item

* Star item one
* Star item two

+ Plus item one
+ Plus item two

- Loose list item one

- Loose list item two

- Item with a nested list
  - Nested item one
  - Nested item two
    - Deeper item
- Back to the outer list

- Item with a second paragraph

  The second paragraph is indented to the content column.

- Item with code inside

      indented code inside a list item

## Ordered lists

1. First
2. Second
3. Third

1) Parenthesis style
2) Second with parenthesis

7. A list that starts at seven
8. Eight

1. Ordered with a nested bullet list
   - Nested bullet
   - Another nested bullet
2. Second ordered item

## Indented code

    indented code line one
    indented code line two

    after a blank line, still the same code block

## Fenced code

```
plain fence with no info string
```

```swift
let greeting = "Hello"
print(greeting) // a #comment that is not a tag

let afterBlank = [[1, 2], [3]]
```

~~~python
def tilde_fence():
    return "~~~ inside is fine"
~~~

````markdown
```
a fence inside a longer fence
```
````

## HTML

<div class="note">
  Raw HTML block. Halo keeps it as text.
</div>

<!-- An HTML comment block -->

Inline <span>HTML</span> inside a paragraph, and <br/> a void tag.

## Link reference definitions

[ref]: https://example.com/reference "Reference title"
[collapsed]: https://example.com/collapsed
[shortcut]: <https://example.com/shortcut>

## Emphasis and strong

Text with *emphasis*, _underscore emphasis_, **strong**, __underscore strong__,
***strong emphasis***, and *nested **strong** inside*.

Intraword un_der_scores stay text, and so does a lone * star.

## Code spans

Use `code`, ``code with ` backtick``, and `` `spaced` `` spans.

A `#tag` inside code is not a tag, and neither is `[[link]]`.

## Links

An [inline link](https://example.com) and one [with a title](https://example.com/t "Title").

A [link with a relative path](notes/Plan.md) and [one with spaces](<Q1 planning.md>).

A [full reference][ref], a [collapsed][] reference, and a [shortcut] reference.

Autolinks: <https://example.com/auto> and <mailto:someone@example.com>.

## Images

An ![inline image](https://example.com/image.png) and ![a reference image][ref].

## Escapes and entities

Backslash escapes: \*not emphasis\*, \[not a link\], \# not a heading, \`not code\`.

Entities: &amp; &copy; &#35; &#x23; &nbsp;.

## GFM strikethrough

This is ~~deleted~~ text.

## GFM tables

| Name | Value | Note |
| :--- | ----: | :--: |
| one | 1 | `code` |
| two | 2 | **bold** |
| three | 3 | a \| pipe |

Column | Without | Outer pipes
------ | ------- | -----------
a | b | c

## GFM task lists

- [ ] An open task
- [x] A done task
- [ ] A task with *emphasis*

## Mixed content at the end

Final paragraph with a trailing newline.
