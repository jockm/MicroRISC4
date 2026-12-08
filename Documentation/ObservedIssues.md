# Observed Issues

## Where do we go from here? (Phase 5)

We are approaching the theoretical limits of performance with MR4.  Phase 5 will be about getting as close to them as possible, while also enchaning the Mr4OS, New Floating/Vector types, Act4 Language, and generally making it ready for prime time.  Areas of focus are:

### Speed
Section 5 of (Roadmap Phase4)[Roadmap_Phase4.md] details what are believed to be the reasonable speed maximums.  We need to see just how close to the high end of those ranges we can get.  Up tille now we have mostly been satisfied with hitting the lower end of the numbers, but I would like to get as high as is reasonably possible. 

### Mr4OS

#### ThinServer
The Colorlight board we are currently using does not have enough biditectional IO available to implement a SD Card, or anything besides a uart really.  With this in mind the (Thin Server)[https://github.com/jockm/ThinServer] project was created.  It provides file serving, a ui server, remote console, and time services.  We need to enhance the OS to support time calls, support using the network file system, switching between local and remote console, and sending and recieving UI messages to the UI server.  This will include some basic examples of UI programs

#### Shell Improvements
We need to enhance the shell to support IO redirection (and the needed OS level calls for this), some basic form of pipelines, as well as enhancing the shell to be a bit more useful with expression evaluation (no matter how simple), if/else, while loops, etc

#### Software Tools and More
We need more unixy tools ala the Software Tools book.  These would include: more, wc, diff, tail, some kind of find files tool, the equivilent of ls -l, a version of mbuild written in act4 for the OS, a runoff/text formatter, etc. Some of these could be combined to make a man like tool to provide in os help.

It would be nice to have a couple of games as well.  Maybe checkers, adventure (if possible), or the like.  Suggestions welcome.

### New Floating Point Type and Vectors
In addition to the existing FP16 type, I would like to introduce a new type FP4x4 which is a 16 bit word with 4 FP4s in it (See the Utility of FP4x4 conversation in Google Gemini's MiniRISC4 notebook).  A simple FP4 type can be implemented as a special case of FP4x4 with only the bottom 4 bits filled.  

And the requisit modifications to the Act4 language, of course.

Once that has been added we can add vectors of FP16 and FP4x4 as optional additional enhancements to the floating point system and Act4 language (we need to discuss what that means)


### Act4 language
I don't have a fixed goal here, but we should look for obvious missing features, build a standard library of useful features (and a way to only bring in just the used code), etc

## Where do we go from here? (Phase 5)
